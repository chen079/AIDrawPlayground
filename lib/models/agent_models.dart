enum AgentMessageRole {
  user,
  assistant;

  static AgentMessageRole fromString(String? value) {
    return value == 'assistant' ? AgentMessageRole.assistant : AgentMessageRole.user;
  }
}

class AgentMessage {
  final String id;
  final AgentMessageRole role;
  final String text;
  final List<String> imageIds;
  final List<String> taskIds;
  final int createdAt;
  final bool isStreaming;
  final String? error;

  const AgentMessage({
    required this.id,
    required this.role,
    required this.text,
    this.imageIds = const [],
    this.taskIds = const [],
    required this.createdAt,
    this.isStreaming = false,
    this.error,
  });

  AgentMessage copyWith({
    String? text,
    List<String>? imageIds,
    List<String>? taskIds,
    bool? isStreaming,
    String? error,
    bool clearError = false,
  }) {
    return AgentMessage(
      id: id,
      role: role,
      text: text ?? this.text,
      imageIds: imageIds ?? this.imageIds,
      taskIds: taskIds ?? this.taskIds,
      createdAt: createdAt,
      isStreaming: isStreaming ?? this.isStreaming,
      error: clearError ? null : (error ?? this.error),
    );
  }

  factory AgentMessage.fromJson(Map<String, dynamic> json) {
    return AgentMessage(
      id: json['id'] as String? ?? '',
      role: AgentMessageRole.fromString(json['role'] as String?),
      text: json['text'] as String? ?? '',
      imageIds: (json['imageIds'] as List?)?.whereType<String>().toList() ?? const [],
      taskIds: (json['taskIds'] as List?)?.whereType<String>().toList() ?? const [],
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
      isStreaming: false,
      error: json['error'] as String?,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'role': role.name,
        'text': text,
        'imageIds': imageIds,
        'taskIds': taskIds,
        'createdAt': createdAt,
        if (error != null) 'error': error,
      };
}

class AgentConversation {
  final String id;
  final String title;
  final int createdAt;
  final int updatedAt;
  final List<AgentMessage> messages;
  /// 历史对话分支快照（编辑历史消息重发时自动保留旧分支，可在分支间无缝切换）
  final List<List<AgentMessage>> branches;
  final int activeBranchIndex;

  const AgentConversation({
    required this.id,
    required this.title,
    required this.createdAt,
    required this.updatedAt,
    this.messages = const [],
    this.branches = const [],
    this.activeBranchIndex = 0,
  });

  int get branchCount => branches.isEmpty ? 1 : branches.length;

  AgentConversation copyWith({
    String? title,
    int? updatedAt,
    List<AgentMessage>? messages,
    List<List<AgentMessage>>? branches,
    int? activeBranchIndex,
  }) {
    return AgentConversation(
      id: id,
      title: title ?? this.title,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      messages: messages ?? this.messages,
      branches: branches ?? this.branches,
      activeBranchIndex: activeBranchIndex ?? this.activeBranchIndex,
    );
  }

  factory AgentConversation.fromJson(Map<String, dynamic> json) {
    final parsedMessages = (json['messages'] as List?)
            ?.whereType<Map>()
            .map((e) => AgentMessage.fromJson(Map<String, dynamic>.from(e)))
            .toList() ??
        const <AgentMessage>[];
    final parsedBranches = (json['branches'] as List?)
            ?.whereType<List>()
            .map(
              (b) => b
                  .whereType<Map>()
                  .map((e) => AgentMessage.fromJson(Map<String, dynamic>.from(e)))
                  .toList(),
            )
            .toList() ??
        const <List<AgentMessage>>[];
    return AgentConversation(
      id: json['id'] as String? ?? '',
      title: json['title'] as String? ?? '新对话',
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
      updatedAt: (json['updatedAt'] as num?)?.toInt() ?? 0,
      messages: parsedMessages,
      branches: parsedBranches,
      activeBranchIndex: (json['activeBranchIndex'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'createdAt': createdAt,
        'updatedAt': updatedAt,
        'messages': messages.map((e) => e.toJson()).toList(),
        if (branches.isNotEmpty)
          'branches': branches
              .map((b) => b.map((m) => m.toJson()).toList())
              .toList(),
        if (activeBranchIndex != 0) 'activeBranchIndex': activeBranchIndex,
      };
}
