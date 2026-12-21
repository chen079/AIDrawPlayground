import 'package:flutter/material.dart';

/// 参考图角色分工（类似 Google Whisk / Midjourney --sref / --cref / --oref）
enum ReferenceImageRole {
  general,
  subject,
  style,
  scene,
  composition,
  palette;

  static ReferenceImageRole fromString(String? value) {
    for (final r in ReferenceImageRole.values) {
      if (r.name == value) return r;
    }
    return ReferenceImageRole.general;
  }

  String get labelZh => switch (this) {
        ReferenceImageRole.general => '通用参考',
        ReferenceImageRole.subject => '主体 / 人物',
        ReferenceImageRole.style => '画风 / 风格',
        ReferenceImageRole.scene => '场景 / 背景',
        ReferenceImageRole.composition => '构图 / 姿态',
        ReferenceImageRole.palette => '配色 / 光影',
      };

  String get shortLabelZh => switch (this) {
        ReferenceImageRole.general => '通用',
        ReferenceImageRole.subject => '主体',
        ReferenceImageRole.style => '风格',
        ReferenceImageRole.scene => '场景',
        ReferenceImageRole.composition => '构图',
        ReferenceImageRole.palette => '配色',
      };

  String get labelEn => switch (this) {
        ReferenceImageRole.general => 'General',
        ReferenceImageRole.subject => 'Subject',
        ReferenceImageRole.style => 'Style',
        ReferenceImageRole.scene => 'Scene',
        ReferenceImageRole.composition => 'Composition',
        ReferenceImageRole.palette => 'Palette',
      };

  IconData get icon => switch (this) {
        ReferenceImageRole.general => Icons.image_outlined,
        ReferenceImageRole.subject => Icons.person_outline_rounded,
        ReferenceImageRole.style => Icons.palette_outlined,
        ReferenceImageRole.scene => Icons.landscape_outlined,
        ReferenceImageRole.composition => Icons.grid_goldenratio_rounded,
        ReferenceImageRole.palette => Icons.wb_sunny_outlined,
      };

  /// 发送给图像模型时自动拼接的角色语义指令
  String get promptDirective => switch (this) {
        ReferenceImageRole.general => '',
        ReferenceImageRole.subject =>
          'preserve the main subject, character identity, and key visual details',
        ReferenceImageRole.style =>
          'apply the artistic style, brushwork, rendering texture, and visual aesthetic',
        ReferenceImageRole.scene =>
          'use the environment, setting, architecture, and background atmosphere',
        ReferenceImageRole.composition =>
          'follow the composition, camera framing, perspective, and subject pose',
        ReferenceImageRole.palette =>
          'match the color palette, lighting mood, and tonal contrast',
      };

  /// 将有序参考图列表的角色分工格式化为模型指令块（仅在存在非通用角色或自定义备注时生成）
  static String formatRolesForPrompt(
    List<({ReferenceImageRole role, String? note})> items,
  ) {
    final lines = <String>[];
    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      final note = item.note?.trim() ?? '';
      if (item.role == ReferenceImageRole.general && note.isEmpty) continue;
      final directive = item.role.promptDirective;
      final detail = [
        if (directive.isNotEmpty) directive,
        if (note.isNotEmpty) note,
      ].join('; ');
      lines.add('- [image ${i + 1}] (${item.role.labelEn}): $detail');
    }
    if (lines.isEmpty) return '';
    return 'Reference image roles:\n${lines.join('\n')}';
  }
}

/// 角色 / 风格资产库（按相册名称自动分库，可独立配置默认角色、“自动存入生成图”与“同步到手机相册”）
class AssetLibrary {
  final String id;
  final String name;
  final ReferenceImageRole defaultRole;
  final String? roleNote;
  final String? defaultPromptSuffix;
  /// 开启后：在满足自动存入规则时，成图会自动归入此资料库
  final bool autoSaveGenerated;
  /// 若从手机相册/分享导入，记录对应的源相册名称
  final String? sourceAlbumName;
  /// 开启后：每次向本资料库存入新图（自动存入或手动存入），同步写入手机对应相册
  final bool syncToAlbum;
  /// 桌面端直接引用的本地文件夹路径（零复制直连，支持自动刷新与生成图直写该文件夹）
  final String? linkedFolderPath;
  final int createdAt;
  final int updatedAt;

  const AssetLibrary({
    required this.id,
    required this.name,
    this.defaultRole = ReferenceImageRole.subject,
    this.roleNote,
    this.defaultPromptSuffix,
    this.autoSaveGenerated = false,
    this.sourceAlbumName,
    this.syncToAlbum = false,
    this.linkedFolderPath,
    required this.createdAt,
    required this.updatedAt,
  });

  bool get isFromAlbum =>
      sourceAlbumName != null && sourceAlbumName!.trim().isNotEmpty;

  bool get isLinkedFolder =>
      linkedFolderPath != null && linkedFolderPath!.trim().isNotEmpty;

  String get effectiveAlbumName =>
      isFromAlbum ? sourceAlbumName!.trim() : name.trim();

  AssetLibrary copyWith({
    String? name,
    ReferenceImageRole? defaultRole,
    String? roleNote,
    bool clearRoleNote = false,
    String? defaultPromptSuffix,
    bool clearPromptSuffix = false,
    bool? autoSaveGenerated,
    String? sourceAlbumName,
    bool clearSourceAlbumName = false,
    bool? syncToAlbum,
    String? linkedFolderPath,
    bool clearLinkedFolderPath = false,
    int? updatedAt,
  }) {
    return AssetLibrary(
      id: id,
      name: name ?? this.name,
      defaultRole: defaultRole ?? this.defaultRole,
      roleNote: clearRoleNote ? null : (roleNote ?? this.roleNote),
      defaultPromptSuffix: clearPromptSuffix
          ? null
          : (defaultPromptSuffix ?? this.defaultPromptSuffix),
      autoSaveGenerated: autoSaveGenerated ?? this.autoSaveGenerated,
      sourceAlbumName: clearSourceAlbumName
          ? null
          : (sourceAlbumName ?? this.sourceAlbumName),
      syncToAlbum: syncToAlbum ?? this.syncToAlbum,
      linkedFolderPath: clearLinkedFolderPath
          ? null
          : (linkedFolderPath ?? this.linkedFolderPath),
      createdAt: createdAt,
      updatedAt: updatedAt ?? DateTime.now().millisecondsSinceEpoch,
    );
  }

  factory AssetLibrary.fromJson(Map<String, dynamic> json) {
    final now = DateTime.now().millisecondsSinceEpoch;
    return AssetLibrary(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '未命名资产库',
      defaultRole: ReferenceImageRole.fromString(
        json['defaultRole'] as String? ?? ReferenceImageRole.subject.name,
      ),
      roleNote: json['roleNote'] as String?,
      defaultPromptSuffix: json['defaultPromptSuffix'] as String?,
      autoSaveGenerated: json['autoSaveGenerated'] as bool? ?? false,
      sourceAlbumName: json['sourceAlbumName'] as String?,
      syncToAlbum: json['syncToAlbum'] as bool? ?? false,
      linkedFolderPath: json['linkedFolderPath'] as String?,
      createdAt: (json['createdAt'] as num?)?.toInt() ?? now,
      updatedAt: (json['updatedAt'] as num?)?.toInt() ?? now,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'defaultRole': defaultRole.name,
        if (roleNote != null && roleNote!.trim().isNotEmpty) 'roleNote': roleNote,
        if (defaultPromptSuffix != null && defaultPromptSuffix!.trim().isNotEmpty)
          'defaultPromptSuffix': defaultPromptSuffix,
        'autoSaveGenerated': autoSaveGenerated,
        if (sourceAlbumName != null && sourceAlbumName!.trim().isNotEmpty)
          'sourceAlbumName': sourceAlbumName,
        if (syncToAlbum) 'syncToAlbum': true,
        if (linkedFolderPath != null && linkedFolderPath!.trim().isNotEmpty)
          'linkedFolderPath': linkedFolderPath,
        'createdAt': createdAt,
        'updatedAt': updatedAt,
      };
}

/// 资产库内的单张图片条目（支持在库内勾选若干张作为参考资产；本地持久存储并复用图床 SHA-256 缓存）
class ReferenceAssetItem {
  final String id;
  final String libraryId;
  final String name;
  final String imageId;
  final String mimeType;
  final ReferenceImageRole role;
  final String? note;
  /// 是否由用户主动为该图片设置了自定义名称（用于引用标签显示：自定义名优先于「资料库名·序号」）
  final bool hasCustomName;
  /// 是否勾选为该角色/风格库的“参考资产”（引用此库时仅附带勾选的图）
  final bool selectedAsReference;
  /// 是否为 AI 生成后自动存入的成品图
  final bool isGeneratedOutput;
  /// 图片内容 SHA-256，用于同库重复导入去重
  final String? contentHash;
  /// 桌面直连本地文件的大小与修改时间指纹（`<size>:<mtimeMs>`），用于检测原文件被编辑后重新计算哈希
  final String? sourceFileStamp;
  final int createdAt;
  /// 元数据编辑时间戳（用于跨端 LWW 合并；仅引用查看刷新 lastUsedAt 时不更新此字段，防止误复活已删条目）
  final int updatedAt;
  final int lastUsedAt;

  const ReferenceAssetItem({
    required this.id,
    this.libraryId = 'default',
    required this.name,
    this.hasCustomName = false,
    required this.imageId,
    this.mimeType = 'image/png',
    this.role = ReferenceImageRole.general,
    this.note,
    this.selectedAsReference = false,
    this.isGeneratedOutput = false,
    this.contentHash,
    this.sourceFileStamp,
    required this.createdAt,
    int? updatedAt,
    required this.lastUsedAt,
  }) : updatedAt = updatedAt ?? createdAt;

  ReferenceAssetItem copyWith({
    String? libraryId,
    String? name,
    bool? hasCustomName,
    ReferenceImageRole? role,
    String? note,
    bool clearNote = false,
    bool? selectedAsReference,
    bool? isGeneratedOutput,
    String? contentHash,
    String? sourceFileStamp,
    int? updatedAt,
    int? lastUsedAt,
  }) {
    return ReferenceAssetItem(
      id: id,
      libraryId: libraryId ?? this.libraryId,
      name: name ?? this.name,
      hasCustomName: hasCustomName ?? this.hasCustomName,
      imageId: imageId,
      mimeType: mimeType,
      role: role ?? this.role,
      note: clearNote ? null : (note ?? this.note),
      selectedAsReference: selectedAsReference ?? this.selectedAsReference,
      isGeneratedOutput: isGeneratedOutput ?? this.isGeneratedOutput,
      contentHash: contentHash ?? this.contentHash,
      sourceFileStamp: sourceFileStamp ?? this.sourceFileStamp,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      lastUsedAt: lastUsedAt ?? this.lastUsedAt,
    );
  }

  factory ReferenceAssetItem.fromJson(Map<String, dynamic> json) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final created = (json['createdAt'] as num?)?.toInt() ?? now;
    final lastUsed = (json['lastUsedAt'] as num?)?.toInt() ?? created;
    final parsedUpdated = (json['updatedAt'] as num?)?.toInt();
    return ReferenceAssetItem(
      id: json['id'] as String? ?? '',
      libraryId: json['libraryId'] as String? ?? 'default',
      name: json['name'] as String? ?? '未命名资产',
      hasCustomName: json['hasCustomName'] as bool? ?? false,
      imageId: json['imageId'] as String? ?? '',
      mimeType: json['mimeType'] as String? ?? 'image/png',
      role: ReferenceImageRole.fromString(json['role'] as String?),
      note: json['note'] as String?,
      selectedAsReference: json['selectedAsReference'] as bool? ?? false,
      isGeneratedOutput: json['isGeneratedOutput'] as bool? ?? false,
      contentHash: json['contentHash'] as String?,
      sourceFileStamp: json['sourceFileStamp'] as String?,
      createdAt: created,
      updatedAt: parsedUpdated ?? (lastUsed > created ? lastUsed : created),
      lastUsedAt: lastUsed,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'libraryId': libraryId,
        'name': name,
        if (hasCustomName) 'hasCustomName': true,
        'imageId': imageId,
        'mimeType': mimeType,
        'role': role.name,
        if (note != null && note!.trim().isNotEmpty) 'note': note,
        'selectedAsReference': selectedAsReference,
        if (isGeneratedOutput) 'isGeneratedOutput': true,
        if (contentHash != null && contentHash!.isNotEmpty)
          'contentHash': contentHash,
        if (sourceFileStamp != null && sourceFileStamp!.isNotEmpty)
          'sourceFileStamp': sourceFileStamp,
        'createdAt': createdAt,
        'updatedAt': updatedAt,
        'lastUsedAt': lastUsedAt,
      };
}

/// 跨库组合套组（情绪板 Moodboard）：一键同时挂载多个角色/风格库的参考资产
class ReferenceAssetPack {
  final String id;
  final String name;
  final String description;
  final List<String> assetIds;
  final String? defaultPromptSuffix;
  final int createdAt;
  final int updatedAt;

  const ReferenceAssetPack({
    required this.id,
    required this.name,
    this.description = '',
    required this.assetIds,
    this.defaultPromptSuffix,
    required this.createdAt,
    int? updatedAt,
  }) : updatedAt = updatedAt ?? createdAt;

  ReferenceAssetPack copyWith({
    String? name,
    String? description,
    List<String>? assetIds,
    String? defaultPromptSuffix,
    bool clearPromptSuffix = false,
    int? updatedAt,
  }) {
    return ReferenceAssetPack(
      id: id,
      name: name ?? this.name,
      description: description ?? this.description,
      assetIds: assetIds ?? this.assetIds,
      defaultPromptSuffix: clearPromptSuffix
          ? null
          : (defaultPromptSuffix ?? this.defaultPromptSuffix),
      createdAt: createdAt,
      updatedAt: updatedAt ?? DateTime.now().millisecondsSinceEpoch,
    );
  }

  factory ReferenceAssetPack.fromJson(Map<String, dynamic> json) {
    final created = (json['createdAt'] as num?)?.toInt() ??
        DateTime.now().millisecondsSinceEpoch;
    return ReferenceAssetPack(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '未命名套组',
      description: json['description'] as String? ?? '',
      assetIds: (json['assetIds'] as List?)?.whereType<String>().toList() ?? const [],
      defaultPromptSuffix: json['defaultPromptSuffix'] as String?,
      createdAt: created,
      updatedAt: (json['updatedAt'] as num?)?.toInt() ?? created,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'description': description,
        'assetIds': assetIds,
        if (defaultPromptSuffix != null && defaultPromptSuffix!.trim().isNotEmpty)
          'defaultPromptSuffix': defaultPromptSuffix,
        'createdAt': createdAt,
        'updatedAt': updatedAt,
      };
}

/// 回收站中被软删除的资产条目（仅本机持久保留，支持一键恢复到原资料库或彻底清理）
class TrashedAssetItem {
  final String id;
  final ReferenceAssetItem item;
  final String originalLibraryName;
  final ReferenceImageRole originalLibraryRole;
  final int deletedAt;

  const TrashedAssetItem({
    required this.id,
    required this.item,
    required this.originalLibraryName,
    this.originalLibraryRole = ReferenceImageRole.subject,
    required this.deletedAt,
  });

  TrashedAssetItem copyWith({
    ReferenceAssetItem? item,
    String? originalLibraryName,
    ReferenceImageRole? originalLibraryRole,
    int? deletedAt,
  }) {
    return TrashedAssetItem(
      id: id,
      item: item ?? this.item,
      originalLibraryName: originalLibraryName ?? this.originalLibraryName,
      originalLibraryRole: originalLibraryRole ?? this.originalLibraryRole,
      deletedAt: deletedAt ?? this.deletedAt,
    );
  }

  factory TrashedAssetItem.fromJson(Map<String, dynamic> json) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final rawItem = json['item'];
    final parsedItem = rawItem is Map
        ? ReferenceAssetItem.fromJson(Map<String, dynamic>.from(rawItem))
        : ReferenceAssetItem(
            id: json['id'] as String? ?? '',
            name: '未命名资产',
            imageId: '',
            createdAt: now,
            lastUsedAt: now,
          );
    return TrashedAssetItem(
      id: (json['id'] as String?)?.isNotEmpty == true
          ? json['id'] as String
          : parsedItem.id,
      item: parsedItem,
      originalLibraryName:
          (json['originalLibraryName'] as String?)?.trim().isNotEmpty == true
              ? (json['originalLibraryName'] as String).trim()
              : '默认资产库',
      originalLibraryRole: ReferenceImageRole.fromString(
        json['originalLibraryRole'] as String? ?? parsedItem.role.name,
      ),
      deletedAt: (json['deletedAt'] as num?)?.toInt() ?? now,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'item': item.toJson(),
        'originalLibraryName': originalLibraryName,
        'originalLibraryRole': originalLibraryRole.name,
        'deletedAt': deletedAt,
      };
}
