import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:uuid/uuid.dart';

import '../../domain/image_utils.dart';
import '../../models/agent_models.dart';
import '../../models/task_models.dart';
import '../../state/agent_controller.dart';
import '../../state/services_provider.dart';
import '../widgets/app_toast.dart';
import '../widgets/confirm_dialog.dart';
import '../widgets/stored_image_view.dart';
import 'lightbox_screen.dart';

/// 现代化 Agent 多轮对话创作页
class AgentTab extends ConsumerStatefulWidget {
  const AgentTab({super.key});

  @override
  ConsumerState<AgentTab> createState() => _AgentTabState();
}

class _AgentTabState extends ConsumerState<AgentTab> {
  static const _uuid = Uuid();
  final TextEditingController _inputCtrl = TextEditingController();
  final ScrollController _scrollCtrl = ScrollController();
  final ImagePicker _picker = ImagePicker();
  final List<InputImageDraft> _attachments = [];
  bool _showScrollToBottom = false;

  @override
  void initState() {
    super.initState();
    _scrollCtrl.addListener(_onScrollChanged);
  }

  void _onScrollChanged() {
    if (!_scrollCtrl.hasClients) return;
    final distFromBottom =
        _scrollCtrl.position.maxScrollExtent - _scrollCtrl.position.pixels;
    final shouldShow = distFromBottom > 180;
    if (shouldShow != _showScrollToBottom && mounted) {
      setState(() => _showScrollToBottom = shouldShow);
    }
  }

  void _scrollToBottom() {
    if (!_scrollCtrl.hasClients) return;
    _scrollCtrl.animateTo(
      _scrollCtrl.position.maxScrollExtent + 120,
      duration: const Duration(milliseconds: 240),
      curve: Curves.easeOut,
    );
  }

  @override
  void dispose() {
    _scrollCtrl.removeListener(_onScrollChanged);
    _inputCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  Future<void> _renameConversationDialog(AgentConversation c) async {
    final ctrl = TextEditingController(text: c.title);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('重命名对话'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(hintText: '输入新对话标题'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    final next = ctrl.text.trim();
    ctrl.dispose();
    if (ok == true && next.isNotEmpty) {
      await ref.read(agentProvider.notifier).renameConversation(c.id, next);
      if (mounted) AppToast.success(context, '对话标题已更新');
    }
  }

  Future<void> _pickAttachment() async {
    final file = await _picker.pickImage(source: ImageSource.gallery);
    if (file == null) return;
    final bytes = await file.readAsBytes();
    setState(() {
      _attachments.add(
        InputImageDraft(
          id: _uuid.v4(),
          bytes: bytes,
          mimeType: ImageUtils.detectMimeFromBytes(bytes),
        ),
      );
    });
  }

  Future<void> _send() async {
    final text = _inputCtrl.text.trim();
    if (text.isEmpty) return;
    final att = List<InputImageDraft>.from(_attachments);
    _inputCtrl.clear();
    setState(() => _attachments.clear());

    await ref.read(agentProvider.notifier).sendMessage(text, attachments: att);
    if (_scrollCtrl.hasClients) {
      _scrollCtrl.animateTo(
        _scrollCtrl.position.maxScrollExtent + 200,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    }
  }

  void _openConversationList() {
    final agentState = ref.read(agentProvider);
    final privacy = ref.read(privacyModeProvider);
    final visibleConvs = agentState.conversations
        .where((c) => !privacy.isConversationHidden(c.id, c.createdAt))
        .toList();
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.add_comment_outlined),
              title: const Text('新建 Agent 对话'),
              onTap: () {
                Navigator.of(ctx).pop();
                ref.read(agentProvider.notifier).createNewConversation();
              },
            ),
            const Divider(height: 1),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: visibleConvs.length,
                itemBuilder: (_, idx) {
                  final c = visibleConvs[idx];
                  final selected = c.id == agentState.activeConversationId;
                  return ListTile(
                    selected: selected,
                    leading: const Icon(Icons.chat_bubble_outline_rounded, size: 18),
                    title: Text(c.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text('${c.messages.length} 条消息'),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: '重命名',
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(Icons.drive_file_rename_outline_rounded,
                              size: 18),
                          onPressed: () {
                            Navigator.of(ctx).pop();
                            _renameConversationDialog(c);
                          },
                        ),
                        IconButton(
                          tooltip: '删除',
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(Icons.delete_outline_rounded, size: 18),
                          onPressed: () async {
                            final ok = await ConfirmDialog.show(
                              ctx,
                              title: '删除对话',
                              content: '确定删除对话「${c.title}」及其全部记录吗？',
                              confirmLabel: '删除',
                              destructive: true,
                            );
                            if (!ok) return;
                            await ref
                                .read(agentProvider.notifier)
                                .deleteConversation(c.id);
                            if (ctx.mounted) {
                              AppToast.success(ctx, '已删除对话');
                              Navigator.of(ctx).pop();
                            }
                          },
                        ),
                      ],
                    ),
                    onTap: () {
                      ref.read(agentProvider.notifier).selectConversation(c.id);
                      Navigator.of(ctx).pop();
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _editAndBranchMessage(int msgIdx, String currentText) async {
    final ctrl = TextEditingController(text: currentText);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('编辑并创建新分支'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLines: 4,
          decoration: const InputDecoration(hintText: '修改该轮指令并从此处分叉重新生成'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('重发新分支'),
          ),
        ],
      ),
    );
    final nextText = ctrl.text.trim();
    ctrl.dispose();
    if (ok == true && nextText.isNotEmpty) {
      await ref.read(agentProvider.notifier).editAndResendFromMessage(msgIdx, nextText);
    }
  }

  @override
  Widget build(BuildContext context) {
    final agentState = ref.watch(agentProvider);
    final settings = ref.watch(settingsProvider);
    final privacy = ref.watch(privacyModeProvider);
    final rawConv = agentState.activeConversation;
    final conv = (rawConv != null &&
            privacy.isConversationHidden(rawConv.id, rawConv.createdAt))
        ? null
        : rawConv;
    final theme = Theme.of(context);

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 960),
        child: Column(
          children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
          child: Row(
            children: [
              Expanded(
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: _openConversationList,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                    decoration: BoxDecoration(
                      color: theme.cardColor.withValues(alpha: 0.85),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: theme.dividerColor.withValues(alpha: 0.85),
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(
                            alpha: theme.brightness == Brightness.dark ? 0.2 : 0.04,
                          ),
                          blurRadius: 12,
                          offset: const Offset(0, 3),
                        ),
                      ],
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.forum_outlined, size: 16),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Text(
                            conv?.title ?? '新对话',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelLarge,
                          ),
                        ),
                        const Icon(Icons.unfold_more_rounded, size: 16),
                      ],
                    ),
                  ),
                ),
              ),
              if (conv != null && conv.branchCount > 1) ...[
                const SizedBox(width: 6),
                Container(
                  height: 36,
                  decoration: BoxDecoration(
                    color: theme.cardColor,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: theme.dividerColor),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                        icon: const Icon(Icons.chevron_left_rounded, size: 16),
                        onPressed: conv.activeBranchIndex > 0 && !agentState.isRunning
                            ? () => ref
                                .read(agentProvider.notifier)
                                .switchBranch(conv.activeBranchIndex - 1)
                            : null,
                      ),
                      Text(
                        '${conv.activeBranchIndex + 1}/${conv.branchCount}',
                        style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                        icon: const Icon(Icons.chevron_right_rounded, size: 16),
                        onPressed: conv.activeBranchIndex < conv.branchCount - 1 &&
                                !agentState.isRunning
                            ? () => ref
                                .read(agentProvider.notifier)
                                .switchBranch(conv.activeBranchIndex + 1)
                            : null,
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(width: 6),
              IconButton(
                tooltip: settings.agentWebSearch ? '已开启 Agent 联网搜索' : '开启 Agent 联网搜索',
                onPressed: () {
                  final next = !settings.agentWebSearch;
                  ref
                      .read(settingsProvider.notifier)
                      .updateSettings(settings.copyWith(agentWebSearch: next));
                  AppToast.info(
                    context,
                    next ? '已开启 Agent 联网搜索' : '已关闭 Agent 联网搜索',
                  );
                },
                icon: Icon(
                  Icons.travel_explore_rounded,
                  size: 19,
                  color: settings.agentWebSearch
                      ? theme.colorScheme.primary
                      : theme.colorScheme.onSurfaceVariant,
                ),
              ),
              IconButton.filledTonal(
                onPressed: () => ref.read(agentProvider.notifier).createNewConversation(),
                tooltip: '新建对话',
                icon: const Icon(Icons.add_rounded, size: 20),
              ),
            ],
          ),
        ),

        Expanded(
          child: (conv == null || conv.messages.isEmpty)
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Container(
                      constraints: const BoxConstraints(maxWidth: 348),
                      padding: const EdgeInsets.fromLTRB(24, 26, 24, 24),
                      decoration: BoxDecoration(
                        color: theme.cardColor,
                        borderRadius: BorderRadius.circular(28),
                        border: Border.all(
                          color: theme.colorScheme.primary.withValues(alpha: 0.2),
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
                            width: 56,
                            height: 56,
                            decoration: BoxDecoration(
                              color: theme.colorScheme.primary,
                              borderRadius: BorderRadius.circular(18),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.18),
                                  blurRadius: 14,
                                  offset: const Offset(0, 5),
                                ),
                              ],
                            ),
                            child: Icon(
                              Icons.auto_awesome_rounded,
                              size: 27,
                              color: theme.colorScheme.onPrimary,
                            ),
                          ),
                          const SizedBox(height: 14),
                          Text(
                            'Agent 多轮创作',
                            style: theme.textTheme.titleMedium
                                ?.copyWith(fontWeight: FontWeight.w700),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            '像聊天一样连续生图与迭代修图，自动衔接上下文参考图，生成结果同步归档到画廊。',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                              height: 1.45,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                )
              : Stack(
                  children: [
                    ListView.builder(
                      controller: _scrollCtrl,
                      padding: const EdgeInsets.all(14),
                      itemCount: conv.messages.length,
                      itemBuilder: (_, idx) {
                        final msg = conv.messages[idx];
                        final isUser = msg.role == AgentMessageRole.user;
                        return Align(
                          alignment:
                              isUser ? Alignment.centerRight : Alignment.centerLeft,
                          child: Container(
                            margin: const EdgeInsets.symmetric(vertical: 5),
                            padding: const EdgeInsets.all(13),
                            constraints: BoxConstraints(
                              maxWidth: MediaQuery.of(context).size.width * 0.86,
                            ),
                            decoration: BoxDecoration(
                              color: isUser
                                  ? theme.colorScheme.primaryContainer
                                      .withValues(alpha: 0.65)
                                  : theme.cardColor,
                              borderRadius: BorderRadius.only(
                                topLeft: const Radius.circular(20),
                                topRight: const Radius.circular(20),
                                bottomLeft: Radius.circular(isUser ? 20 : 6),
                                bottomRight: Radius.circular(isUser ? 6 : 20),
                              ),
                              border: Border.all(
                                color: isUser
                                    ? theme.colorScheme.primary
                                        .withValues(alpha: 0.24)
                                    : theme.dividerColor,
                              ),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(
                                    alpha: theme.brightness == Brightness.dark
                                        ? 0.18
                                        : 0.04,
                                  ),
                                  blurRadius: 10,
                                  offset: const Offset(0, 3),
                                ),
                              ],
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (msg.text.isNotEmpty)
                                  MarkdownBody(data: msg.text, selectable: true),
                                if (isUser && !agentState.isRunning)
                                  Align(
                                    alignment: Alignment.centerRight,
                                    child: TextButton.icon(
                                      style: TextButton.styleFrom(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 6,
                                          vertical: 2,
                                        ),
                                        minimumSize: const Size(0, 26),
                                        visualDensity: VisualDensity.compact,
                                      ),
                                      onPressed: () =>
                                          _editAndBranchMessage(idx, msg.text),
                                      icon: const Icon(Icons.call_split_rounded,
                                          size: 13),
                                      label: const Text(
                                        '编辑分支',
                                        style: TextStyle(fontSize: 11),
                                        maxLines: 1,
                                        softWrap: false,
                                      ),
                                    ),
                                  ),
                                if (!isUser && !msg.isStreaming)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 4),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        if (msg.text.isNotEmpty)
                                          TextButton.icon(
                                            style: TextButton.styleFrom(
                                              padding: const EdgeInsets.symmetric(
                                                horizontal: 6,
                                                vertical: 2,
                                              ),
                                              minimumSize: const Size(0, 26),
                                              visualDensity: VisualDensity.compact,
                                            ),
                                            onPressed: () {
                                              Clipboard.setData(
                                                  ClipboardData(text: msg.text));
                                              AppToast.success(context, '已复制回复',
                                                  icon: Icons.copy_rounded);
                                            },
                                            icon: const Icon(Icons.copy_rounded,
                                                size: 13),
                                            label: const Text(
                                              '复制',
                                              style: TextStyle(fontSize: 11),
                                              maxLines: 1,
                                              softWrap: false,
                                            ),
                                          ),
                                        if (!agentState.isRunning)
                                          TextButton.icon(
                                            style: TextButton.styleFrom(
                                              padding: const EdgeInsets.symmetric(
                                                horizontal: 6,
                                                vertical: 2,
                                              ),
                                              minimumSize: const Size(0, 26),
                                              visualDensity: VisualDensity.compact,
                                            ),
                                            onPressed: () => ref
                                                .read(agentProvider.notifier)
                                                .regenerateAssistantMessage(idx),
                                            icon: const Icon(Icons.refresh_rounded,
                                                size: 13),
                                            label: const Text(
                                              '重新生成',
                                              style: TextStyle(fontSize: 11),
                                              maxLines: 1,
                                              softWrap: false,
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                if (msg.isStreaming) ...[
                                  const SizedBox(height: 8),
                                  const LinearProgressIndicator(minHeight: 2),
                                ],
                                if (msg.imageIds.isNotEmpty) ...[
                                  const SizedBox(height: 10),
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    children: [
                                      for (var i = 0; i < msg.imageIds.length; i++)
                                        GestureDetector(
                                          onTap: () => Navigator.of(context).push(
                                            MaterialPageRoute(
                                              builder: (_) => LightboxScreen(
                                                imageIds: msg.imageIds,
                                                initialIndex: i,
                                              ),
                                            ),
                                          ),
                                          child: StoredImageView(
                                            imageId: msg.imageIds[i],
                                            width: 185,
                                            height: 185,
                                            memCacheWidth: 420,
                                            borderRadius:
                                                BorderRadius.circular(14),
                                          ),
                                        ),
                                    ],
                                  ),
                                ],
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                    if (_showScrollToBottom)
                      Positioned(
                        right: 14,
                        bottom: 12,
                        child: FloatingActionButton.small(
                          heroTag: 'agent_scroll_bottom',
                          tooltip: '回到底部',
                          onPressed: _scrollToBottom,
                          child: const Icon(Icons.arrow_downward_rounded, size: 18),
                        ),
                      ),
                  ],
                ),
        ),

        Container(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          decoration: BoxDecoration(
            color: theme.bottomSheetTheme.backgroundColor,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
            border: Border(
              top: BorderSide(color: theme.dividerColor.withValues(alpha: 0.85)),
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(
                  alpha: theme.brightness == Brightness.dark ? 0.35 : 0.06,
                ),
                blurRadius: 22,
                offset: const Offset(0, -6),
              ),
            ],
          ),
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_attachments.isNotEmpty) ...[
                  SizedBox(
                    height: 54,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: _attachments.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 8),
                      itemBuilder: (_, idx) => Stack(
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(10),
                            child: Image.memory(
                              _attachments[idx].bytes,
                              width: 54,
                              height: 54,
                              fit: BoxFit.cover,
                            ),
                          ),
                          Positioned(
                            top: 2,
                            right: 2,
                            child: GestureDetector(
                              onTap: () => setState(() => _attachments.removeAt(idx)),
                              child: const CircleAvatar(
                                radius: 9,
                                backgroundColor: Colors.black87,
                                child: Icon(Icons.close, size: 11, color: Colors.white),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                Row(
                  children: [
                    IconButton(
                      onPressed: agentState.isRunning ? null : _pickAttachment,
                      icon: const Icon(Icons.add_photo_alternate_outlined),
                    ),
                    Expanded(
                      child: CallbackShortcuts(
                        bindings: <ShortcutActivator, VoidCallback>{
                          const SingleActivator(LogicalKeyboardKey.enter, control: true):
                              () {
                            if (!agentState.isRunning) _send();
                          },
                        },
                        child: TextField(
                          controller: _inputCtrl,
                          minLines: 1,
                          maxLines: 4,
                          decoration: const InputDecoration(
                            hintText: '告诉 Agent 你想画什么，或如何修改上一张图…',
                            isDense: true,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    agentState.isRunning
                        ? IconButton.filled(
                            onPressed: () =>
                                ref.read(agentProvider.notifier).stopGeneration(),
                            style: IconButton.styleFrom(
                              backgroundColor: theme.colorScheme.error,
                            ),
                            icon: const Icon(Icons.stop_rounded, color: Colors.white),
                          )
                        : IconButton.filled(
                            onPressed: _send,
                            icon: const Icon(Icons.arrow_upward_rounded, size: 20),
                          ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
        ),
      ),
    );
  }
}
