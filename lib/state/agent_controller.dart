import 'dart:async';
import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../domain/image_utils.dart';
import '../models/agent_models.dart';
import '../models/api_profile.dart';
import '../models/app_settings.dart';
import '../models/task_models.dart';
import '../providers_api/provider_types.dart';
import 'services_provider.dart';
import 'tasks_controller.dart';

class AgentState {
  final List<AgentConversation> conversations;
  final String? activeConversationId;
  final bool isRunning;

  const AgentState({
    this.conversations = const [],
    this.activeConversationId,
    this.isRunning = false,
  });

  AgentConversation? get activeConversation {
    if (activeConversationId == null) return null;
    for (final c in conversations) {
      if (c.id == activeConversationId) return c;
    }
    return conversations.isNotEmpty ? conversations.first : null;
  }

  AgentState copyWith({
    List<AgentConversation>? conversations,
    String? activeConversationId,
    bool? isRunning,
  }) {
    return AgentState(
      conversations: conversations ?? this.conversations,
      activeConversationId: activeConversationId ?? this.activeConversationId,
      isRunning: isRunning ?? this.isRunning,
    );
  }
}

/// Agent 多轮对话创作控制器：
/// 支持通过文本对话自动润色/规划提示词并调用当前图像配置生图，生成结果自动同步到画廊与后台保活。
class AgentNotifier extends Notifier<AgentState> {
  static const _uuid = Uuid();
  CancelToken? _activeCancel;

  @override
  AgentState build() => const AgentState();

  Future<void> load() async {
    final list = await ref.read(localDatabaseProvider).loadAgentConversations();
    state = state.copyWith(
      conversations: list,
      activeConversationId: list.isNotEmpty ? list.first.id : null,
    );
  }

  Future<AgentConversation> createNewConversation({String? title}) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final conv = AgentConversation(
      id: _uuid.v4(),
      title: title?.trim().isNotEmpty == true ? title!.trim() : '新对话',
      createdAt: now,
      updatedAt: now,
      messages: const [],
    );
    await ref.read(localDatabaseProvider).putAgentConversation(conv);
    state = state.copyWith(
      conversations: [conv, ...state.conversations],
      activeConversationId: conv.id,
    );
    return conv;
  }

  void selectConversation(String id) {
    state = state.copyWith(activeConversationId: id);
  }

  Future<void> renameConversation(String id, String nextTitle) async {
    final trimmed = nextTitle.trim();
    if (trimmed.isEmpty) return;
    final target = state.conversations.where((c) => c.id == id).firstOrNull;
    if (target == null) return;
    await _saveConversation(
      target.copyWith(
        title: trimmed,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  /// 基于某条助手回复的前一条用户消息创建新分支并重新生成
  Future<void> regenerateAssistantMessage(int assistantMessageIndex) async {
    final conv = state.activeConversation;
    if (conv == null ||
        state.isRunning ||
        assistantMessageIndex <= 0 ||
        assistantMessageIndex >= conv.messages.length) {
      return;
    }
    var userIdx = assistantMessageIndex - 1;
    while (userIdx >= 0 && conv.messages[userIdx].role != AgentMessageRole.user) {
      userIdx--;
    }
    if (userIdx < 0) return;
    await editAndResendFromMessage(userIdx, conv.messages[userIdx].text);
  }

  Future<void> deleteConversation(String id) async {
    await ref.read(localDatabaseProvider).deleteAgentConversation(id);
    await ref.read(cloudSyncServiceProvider).recordTombstone('conv', id);
    final next = state.conversations.where((c) => c.id != id).toList();
    state = state.copyWith(
      conversations: next,
      activeConversationId: next.isNotEmpty ? next.first.id : null,
    );
  }

  /// 切换到历史对话分支
  Future<void> switchBranch(int targetIndex) async {
    final conv = state.activeConversation;
    if (conv == null || state.isRunning) return;
    final allBranches = _normalizedBranches(conv);
    if (targetIndex < 0 || targetIndex >= allBranches.length) return;
    allBranches[conv.activeBranchIndex.clamp(0, allBranches.length - 1)] =
        List<AgentMessage>.from(conv.messages);
    await _saveConversation(
      conv.copyWith(
        messages: List<AgentMessage>.from(allBranches[targetIndex]),
        branches: allBranches,
        activeBranchIndex: targetIndex,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  /// 编辑某条历史用户消息并创建新分支重新发送
  Future<void> editAndResendFromMessage(int messageIndex, String newText) async {
    final conv = state.activeConversation;
    final trimmed = newText.trim();
    if (conv == null ||
        trimmed.isEmpty ||
        state.isRunning ||
        messageIndex < 0 ||
        messageIndex >= conv.messages.length) {
      return;
    }

    final allBranches = _normalizedBranches(conv);
    allBranches[conv.activeBranchIndex.clamp(0, allBranches.length - 1)] =
        List<AgentMessage>.from(conv.messages);

    final prefix = conv.messages.sublist(0, messageIndex);
    final origMsg = conv.messages[messageIndex];
    final restoredAttachments = <InputImageDraft>[];
    final store = ref.read(imageStoreProvider);
    for (final id in origMsg.imageIds) {
      final bytes = await store.readBytes(id);
      if (bytes != null) {
        restoredAttachments.add(
          InputImageDraft(
            id: id,
            bytes: bytes,
            mimeType: ImageUtils.detectMimeFromBytes(bytes),
          ),
        );
      }
    }

    allBranches.add(List<AgentMessage>.from(prefix));
    final newBranchIdx = allBranches.length - 1;
    await _saveConversation(
      conv.copyWith(
        messages: prefix,
        branches: allBranches,
        activeBranchIndex: newBranchIdx,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    await sendMessage(trimmed, attachments: restoredAttachments);
  }

  List<List<AgentMessage>> _normalizedBranches(AgentConversation conv) {
    if (conv.branches.isEmpty) {
      return [List<AgentMessage>.from(conv.messages)];
    }
    return conv.branches.map((b) => List<AgentMessage>.from(b)).toList();
  }

  void stopGeneration() {
    _activeCancel?.cancel('用户停止 Agent 回复');
  }

  /// 发送用户消息：若配置了文本对话模型则先调用 LLM 规划/工具调用，否则直接基于上下文执行多轮图像创作
  Future<void> sendMessage(
    String userText, {
    List<InputImageDraft> attachments = const [],
  }) async {
    final trimmed = userText.trim();
    if (trimmed.isEmpty || state.isRunning) return;

    final conv = state.activeConversation ??
        await createNewConversation(
          title: trimmed.length > 18 ? '${trimmed.substring(0, 18)}…' : trimmed,
        );

    final imageStore = ref.read(imageStoreProvider);
    final attachmentIds = <String>[];
    for (final a in attachments) {
      attachmentIds.add(await imageStore.saveBytes(a.bytes, mimeType: a.mimeType));
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    final userMsg = AgentMessage(
      id: _uuid.v4(),
      role: AgentMessageRole.user,
      text: trimmed,
      imageIds: attachmentIds,
      createdAt: now,
    );
    final assistantMsgId = _uuid.v4();
    final assistantPlaceholder = AgentMessage(
      id: assistantMsgId,
      role: AgentMessageRole.assistant,
      text: '正在思考并准备生成图像…',
      createdAt: now + 1,
      isStreaming: true,
    );

    final title = conv.messages.isEmpty
        ? (trimmed.length > 20 ? '${trimmed.substring(0, 20)}…' : trimmed)
        : conv.title;

    await _saveConversation(
      conv.copyWith(
        title: title,
        updatedAt: now,
        messages: [...conv.messages, userMsg, assistantPlaceholder],
      ),
    );

    state = state.copyWith(isRunning: true);
    _activeCancel = CancelToken();

    try {
      final settings = ref.read(settingsProvider);
      final textProfile = settings.agentApiConfigMode == AgentApiConfigMode.off
          ? settings.profileById(settings.agentTextProfileId)
          : settings.profileById(settings.agentTextProfileId);
      final imageProfile = settings.agentApiConfigMode == AgentApiConfigMode.hybrid
          ? (settings.profileById(settings.agentImageProfileId) ?? settings.activeProfile)
          : (settings.agentApiConfigMode == AgentApiConfigMode.native
              ? (textProfile ?? settings.activeProfile)
              : (settings.profileById(settings.agentImageProfileId) ??
                  settings.activeProfile));

      // 收集本轮可引用的参考图（用户新附带图，或上一轮助手生成的图）
      final refDrafts = List<InputImageDraft>.from(attachments);
      if (refDrafts.isEmpty && conv.messages.isNotEmpty) {
        final prevWithImg = conv.messages.reversed
            .where((m) => m.imageIds.isNotEmpty)
            .firstOrNull;
        if (prevWithImg != null) {
          final lastId = prevWithImg.imageIds.last;
          final bytes = await imageStore.readBytes(lastId);
          if (bytes != null) {
            refDrafts.add(
              InputImageDraft(
                id: lastId,
                bytes: bytes,
                mimeType: ImageUtils.detectMimeFromBytes(bytes),
              ),
            );
          }
        }
      }

      String finalPrompt = trimmed;
      String assistantReplyText = '';
      bool shouldDraw = true;

      // 如果用户配置了独立的文本 LLM 配置（且非原生单一 Responses 模式），则先请求文本模型进行意图判断与提示词优化
      if (settings.agentApiConfigMode != AgentApiConfigMode.native &&
          textProfile != null &&
          textProfile.baseUrl.trim().isNotEmpty &&
          textProfile.apiKey.trim().isNotEmpty) {
        final llmPlan = await _planWithTextModel(
          textProfile: textProfile,
          history: conv.messages,
          userPrompt: trimmed,
          hasReferenceImage: refDrafts.isNotEmpty,
          cancelToken: _activeCancel!,
        );
        assistantReplyText = llmPlan.reply;
        if (llmPlan.drawPrompt != null && llmPlan.drawPrompt!.trim().isNotEmpty) {
          finalPrompt = llmPlan.drawPrompt!.trim();
          shouldDraw = true;
        } else {
          shouldDraw = false;
        }
      }

      if (!shouldDraw) {
        await _updateAssistantMessage(
          conv.id,
          assistantMsgId,
          (m) => m.copyWith(text: assistantReplyText, isStreaming: false),
        );
        return;
      }

      await _updateAssistantMessage(
        conv.id,
        assistantMsgId,
        (m) => m.copyWith(
          text: assistantReplyText.isNotEmpty
              ? '$assistantReplyText\n\n🎨 正在调用 **${imageProfile.activeModel}** 生成图像…'
              : '🎨 正在调用 **${imageProfile.activeModel}** 生成图像…',
        ),
      );

      final baseParams = ref.read(composerProvider).params;
      final taskParams = settings.agentWebSearch
          ? baseParams.copyWith(googleSearch: true)
          : baseParams;
      final taskId = await ref.read(tasksProvider.notifier).submitSingleTask(
            prompt: finalPrompt,
            params: taskParams,
            profile: imageProfile,
            inputDrafts: refDrafts,
            agentConversationId: conv.id,
            agentRoundId: assistantMsgId,
            awaitCompletion: true,
          );

      final task =
          ref.read(tasksProvider).tasks.where((t) => t.id == taskId).firstOrNull;
      if (task == null || task.status == TaskStatus.error) {
        await _updateAssistantMessage(
          conv.id,
          assistantMsgId,
          (m) => m.copyWith(
            text: assistantReplyText.isNotEmpty
                ? '$assistantReplyText\n\n⚠️ 图像生成失败：${task?.error ?? '未知错误'}'
                : '⚠️ 图像生成失败：${task?.error ?? '未知错误'}',
            taskIds: [taskId],
            isStreaming: false,
            error: task?.error ?? '未知错误',
          ),
        );
        return;
      }

      final elapsed = task.elapsedMs != null
          ? '${(task.elapsedMs! / 1000).toStringAsFixed(1)}s'
          : '';
      final summary = assistantReplyText.isNotEmpty
          ? '$assistantReplyText\n\n✅ 已生成 ${task.outputImageIds.length} 张图像（$elapsed），并同步至画廊。'
          : '✅ 已基于提示词生成 ${task.outputImageIds.length} 张图像（$elapsed），并同步至画廊。\n\n> $finalPrompt';

      await _updateAssistantMessage(
        conv.id,
        assistantMsgId,
        (m) => m.copyWith(
          text: summary,
          imageIds: task.outputImageIds,
          taskIds: [taskId],
          isStreaming: false,
        ),
      );
    } catch (e) {
      await _updateAssistantMessage(
        conv.id,
        assistantMsgId,
        (m) => m.copyWith(
          text: '⚠️ Agent 执行中断：$e',
          isStreaming: false,
          error: '$e',
        ),
      );
    } finally {
      _activeCancel = null;
      state = state.copyWith(isRunning: false);
    }
  }

  Future<({String reply, String? drawPrompt})> _planWithTextModel({
    required ApiProfile textProfile,
    required List<AgentMessage> history,
    required String userPrompt,
    required bool hasReferenceImage,
    required CancelToken cancelToken,
  }) async {
    final dio = ProviderHttpHelper.createDio(textProfile.timeout);
    final url = ProviderHttpHelper.buildUrl(textProfile.baseUrl, 'chat/completions');
    final messages = <Map<String, dynamic>>[
      {
        'role': 'system',
        'content':
            '你是 AI 绘图创作助手。根据用户多轮对话需求，决定是否需要生成/修改图像。'
                '请严格返回 JSON 对象：{"reply":"给用户的简短中文回复","draw_prompt":"如果需生图/修图，提供详细的高质量绘图提示词；如果只是纯聊天不需要生图则设为 null"}。'
                '${hasReferenceImage ? '当前对话已有参考图可供编辑。' : ''}',
      },
      for (final m in history.take(10))
        {
          'role': m.role == AgentMessageRole.user ? 'user' : 'assistant',
          'content': m.text,
        },
      {'role': 'user', 'content': userPrompt},
    ];

    final maxAutoRetries = ref.read(settingsProvider).networkAutoRetryCount;
    final resp = await NetworkRetryHelper.runWithRetry(
      (_) => dio.post(
        url,
        data: {
          'model': textProfile.activeModel,
          'messages': messages,
          'temperature': 0.7,
        },
        cancelToken: cancelToken,
        options: Options(
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer ${textProfile.apiKey.trim()}',
          },
        ),
      ),
      maxRetries: maxAutoRetries,
      cancelToken: cancelToken,
    );

    if ((resp.statusCode ?? 0) < 200 || (resp.statusCode ?? 0) >= 300) {
      return (reply: '', drawPrompt: userPrompt);
    }

    final content =
        ProviderHttpHelper.getByPath(resp.data, 'choices.0.message.content')?.toString() ?? '';
    final jsonMatch = RegExp(r'\{[\s\S]*\}').firstMatch(content);
    if (jsonMatch != null) {
      try {
        final decoded = jsonDecode(jsonMatch.group(0)!);
        if (decoded is Map) {
          return (
            reply: (decoded['reply'] as String?) ?? '',
            drawPrompt: decoded['draw_prompt'] as String?,
          );
        }
      } catch (_) {}
    }
    return (reply: content, drawPrompt: userPrompt);
  }

  Future<void> _updateAssistantMessage(
    String convId,
    String msgId,
    AgentMessage Function(AgentMessage) updater,
  ) async {
    final current = state.conversations.where((c) => c.id == convId).firstOrNull;
    if (current == null) return;
    final nextMessages = current.messages
        .map((m) => m.id == msgId ? updater(m) : m)
        .toList();
    await _saveConversation(
      current.copyWith(
        updatedAt: DateTime.now().millisecondsSinceEpoch,
        messages: nextMessages,
      ),
    );
  }

  Future<void> _saveConversation(AgentConversation conv) async {
    var toSave = conv;
    if (conv.branches.isNotEmpty) {
      final updatedBranches =
          conv.branches.map((b) => List<AgentMessage>.from(b)).toList();
      final idx = conv.activeBranchIndex.clamp(0, updatedBranches.length - 1);
      updatedBranches[idx] = List<AgentMessage>.from(conv.messages);
      toSave = conv.copyWith(branches: updatedBranches, activeBranchIndex: idx);
    }
    await ref.read(localDatabaseProvider).putAgentConversation(toSave);
    final exists = state.conversations.any((c) => c.id == toSave.id);
    final list = exists
        ? state.conversations.map((c) => c.id == toSave.id ? toSave : c).toList()
        : [toSave, ...state.conversations];
    list.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    state = state.copyWith(conversations: list);
  }
}

final agentProvider = NotifierProvider<AgentNotifier, AgentState>(
  AgentNotifier.new,
);
