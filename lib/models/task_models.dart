import 'dart:typed_data';
import 'reference_asset.dart';

class TaskParams {
  final String size;
  final String? aspectRatio;
  final String? resolution;
  final bool googleSearch;
  final bool imageSearch;
  final String? thinkingLevel;
  final String quality;
  final String complexity;
  final String outputFormat;
  final int? outputCompression;
  final String moderation;
  final String? safetyTolerance;
  final int n;
  final bool transparentOutput;
  final String background;
  final bool? watermark;
  final int frameCount;
  final int frameDurationMs;

  const TaskParams({
    this.size = 'auto',
    this.aspectRatio,
    this.resolution,
    this.googleSearch = false,
    this.imageSearch = false,
    this.thinkingLevel,
    this.quality = 'auto',
    this.complexity = 'auto',
    this.outputFormat = 'png',
    this.outputCompression,
    this.moderation = 'auto',
    this.safetyTolerance,
    this.n = 1,
    this.transparentOutput = false,
    this.background = 'auto',
    this.watermark,
    this.frameCount = 9,
    this.frameDurationMs = 200,
  });

  TaskParams copyWith({
    String? size,
    String? aspectRatio,
    bool clearAspectRatio = false,
    String? resolution,
    bool clearResolution = false,
    bool? googleSearch,
    bool? imageSearch,
    String? thinkingLevel,
    bool clearThinkingLevel = false,
    String? quality,
    String? complexity,
    String? outputFormat,
    int? outputCompression,
    bool clearOutputCompression = false,
    String? moderation,
    String? safetyTolerance,
    bool clearSafetyTolerance = false,
    int? n,
    bool? transparentOutput,
    String? background,
    bool? watermark,
    int? frameCount,
    int? frameDurationMs,
  }) {
    final nextBackground = background ?? this.background;
    final nextFormat = outputFormat ?? this.outputFormat;
    final resolvedTransparent = background != null
        ? nextBackground == 'transparent'
        : (transparentOutput ?? this.transparentOutput);
    final supportsComp = nextFormat == 'jpeg' || nextFormat == 'webp';
    final resolvedCompression = clearOutputCompression || !supportsComp
        ? null
        : (outputCompression ?? this.outputCompression)?.clamp(0, 100);

    return TaskParams(
      size: size ?? this.size,
      aspectRatio: clearAspectRatio ? null : (aspectRatio ?? this.aspectRatio),
      resolution: clearResolution ? null : (resolution ?? this.resolution),
      googleSearch: googleSearch ?? this.googleSearch,
      imageSearch: imageSearch ?? this.imageSearch,
      thinkingLevel: clearThinkingLevel ? null : (thinkingLevel ?? this.thinkingLevel),
      quality: quality ?? this.quality,
      complexity: complexity ?? this.complexity,
      outputFormat: nextFormat,
      outputCompression: resolvedCompression,
      moderation: moderation ?? this.moderation,
      safetyTolerance:
          clearSafetyTolerance ? null : (safetyTolerance ?? this.safetyTolerance),
      n: (n ?? this.n).clamp(1, 10),
      transparentOutput: nextFormat == 'jpeg' ? false : resolvedTransparent,
      background: nextFormat == 'jpeg' && nextBackground == 'transparent'
          ? 'opaque'
          : nextBackground,
      watermark: watermark ?? this.watermark,
      frameCount: (frameCount ?? this.frameCount).clamp(2, 16),
      frameDurationMs: (frameDurationMs ?? this.frameDurationMs).clamp(20, 2000),
    );
  }

  factory TaskParams.fromJson(Map<String, dynamic> json) {
    return TaskParams(
      size: json['size'] as String? ?? 'auto',
      aspectRatio: json['aspect_ratio'] as String?,
      resolution: json['resolution'] as String?,
      googleSearch: json['google_search'] as bool? ?? false,
      imageSearch: json['image_search'] as bool? ?? false,
      thinkingLevel: json['thinking_level'] as String?,
      quality: json['quality'] as String? ?? 'auto',
      complexity: json['complexity'] as String? ?? 'auto',
      outputFormat: json['output_format'] as String? ?? 'png',
      outputCompression: (json['output_compression'] as num?)?.toInt(),
      moderation: json['moderation'] as String? ?? 'auto',
      safetyTolerance: json['safety_tolerance'] as String?,
      n: (json['n'] as num?)?.toInt().clamp(1, 10) ?? 1,
      transparentOutput: json['transparent_output'] as bool? ?? false,
      background: json['background'] as String? ?? 'auto',
      watermark: json['watermark'] as bool?,
      frameCount: (json['frame_count'] as num?)?.toInt() ?? 9,
      frameDurationMs: (json['frame_duration_ms'] as num?)?.toInt() ?? 200,
    );
  }

  Map<String, dynamic> toJson() => {
        'size': size,
        if (aspectRatio != null) 'aspect_ratio': aspectRatio,
        if (resolution != null) 'resolution': resolution,
        'google_search': googleSearch,
        'image_search': imageSearch,
        if (thinkingLevel != null) 'thinking_level': thinkingLevel,
        'quality': quality,
        'complexity': complexity,
        'output_format': outputFormat,
        if (outputCompression != null) 'output_compression': outputCompression,
        'moderation': moderation,
        if (safetyTolerance != null) 'safety_tolerance': safetyTolerance,
        'n': n,
        'transparent_output': transparentOutput,
        'background': background,
        if (watermark != null) 'watermark': watermark,
        'frame_count': frameCount,
        'frame_duration_ms': frameDurationMs,
      };
}

enum TaskStatus {
  running,
  done,
  error;

  static TaskStatus fromString(String? value) {
    switch (value) {
      case 'done':
        return TaskStatus.done;
      case 'error':
        return TaskStatus.error;
      case 'running':
      default:
        return TaskStatus.running;
    }
  }
}

/// 异步任务持久化句柄（支持 fal.ai / sub2api-async / 自定义异步服务商断线重连恢复）
class AsyncJobInfo {
  final String kind; // 'fal' | 'custom'
  final String taskId;
  final String? endpoint;
  final String? profileId;

  const AsyncJobInfo({
    required this.kind,
    required this.taskId,
    this.endpoint,
    this.profileId,
  });

  factory AsyncJobInfo.fromJson(Map<String, dynamic> json) {
    return AsyncJobInfo(
      kind: json['kind'] as String? ?? 'custom',
      taskId: json['taskId'] as String? ?? '',
      endpoint: json['endpoint'] as String?,
      profileId: json['profileId'] as String?,
    );
  }

  Map<String, dynamic> toJson() => {
        'kind': kind,
        'taskId': taskId,
        if (endpoint != null) 'endpoint': endpoint,
        if (profileId != null) 'profileId': profileId,
      };
}

class ImageSearchSource {
  final String uri;
  final String title;
  final String? imageUri;
  final String? domain;

  const ImageSearchSource({
    required this.uri,
    required this.title,
    this.imageUri,
    this.domain,
  });

  factory ImageSearchSource.fromJson(Map<String, dynamic> json) {
    return ImageSearchSource(
      uri: json['uri'] as String? ?? '',
      title: json['title'] as String? ?? '',
      imageUri: json['imageUri'] as String?,
      domain: json['domain'] as String?,
    );
  }

  Map<String, dynamic> toJson() => {
        'uri': uri,
        'title': title,
        if (imageUri != null) 'imageUri': imageUri,
        if (domain != null) 'domain': domain,
      };
}

class RemoteImageOutput {
  final int requestIndex;
  final String url;
  final String? downloadError;
  final String? revisedPrompt;
  final Map<String, dynamic>? actualParams;

  const RemoteImageOutput({
    required this.requestIndex,
    required this.url,
    this.downloadError,
    this.revisedPrompt,
    this.actualParams,
  });

  factory RemoteImageOutput.fromJson(Map<String, dynamic> json) {
    return RemoteImageOutput(
      requestIndex: (json['requestIndex'] as num?)?.toInt() ?? 0,
      url: json['url'] as String? ?? '',
      downloadError: json['downloadError'] as String?,
      revisedPrompt: json['revisedPrompt'] as String?,
      actualParams: json['actualParams'] is Map
          ? Map<String, dynamic>.from(json['actualParams'] as Map)
          : null,
    );
  }

  Map<String, dynamic> toJson() => {
        'requestIndex': requestIndex,
        'url': url,
        if (downloadError != null) 'downloadError': downloadError,
        if (revisedPrompt != null) 'revisedPrompt': revisedPrompt,
        if (actualParams != null) 'actualParams': actualParams,
      };
}

class ImageDimensions {
  final int width;
  final int height;

  const ImageDimensions(this.width, this.height);

  factory ImageDimensions.fromJson(Map<String, dynamic> json) {
    return ImageDimensions(
      (json['width'] as num?)?.toInt() ?? 0,
      (json['height'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, dynamic> toJson() => {'width': width, 'height': height};
}

/// 局部裁剪重绘区域（仅发送裁剪出的局部原图与遮罩给模型，生成后再本地羽化无损回贴到原图）
class InpaintCropRect {
  final int x;
  final int y;
  final int width;
  final int height;
  final int sourceWidth;
  final int sourceHeight;
  final int featherPx;

  const InpaintCropRect({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    required this.sourceWidth,
    required this.sourceHeight,
    this.featherPx = 12,
  });

  bool get isValid =>
      width > 0 && height > 0 && sourceWidth > 0 && sourceHeight > 0;

  factory InpaintCropRect.fromJson(Map<String, dynamic> json) {
    return InpaintCropRect(
      x: (json['x'] as num?)?.toInt() ?? 0,
      y: (json['y'] as num?)?.toInt() ?? 0,
      width: (json['width'] as num?)?.toInt() ?? 0,
      height: (json['height'] as num?)?.toInt() ?? 0,
      sourceWidth: (json['sourceWidth'] as num?)?.toInt() ?? 0,
      sourceHeight: (json['sourceHeight'] as num?)?.toInt() ?? 0,
      featherPx: ((json['featherPx'] as num?)?.toInt() ?? 12).clamp(0, 64),
    );
  }

  Map<String, dynamic> toJson() => {
        'x': x,
        'y': y,
        'width': width,
        'height': height,
        'sourceWidth': sourceWidth,
        'sourceHeight': sourceHeight,
        'featherPx': featherPx,
      };
}

class TaskRecord {
  final String id;
  final String prompt;
  final TaskParams params;
  final TaskStatus status;
  final int createdAt;
  final int? startedAt;
  final int? finishedAt;
  /// 最近一次元数据或内容更新时间（用于跨端 LWW 合并，收藏/分组/删图等变更均会刷新）
  final int? updatedAt;
  final int? elapsedMs;
  final String? apiProfileId;
  final String? apiProfileName;
  final String? apiProvider;
  final String? apiModel;
  final String? apiMode;
  final List<String> inputImageIds;
  final List<String> inputImageRoles;
  final List<String> inputImageRoleNotes;
  final List<String> referencedLibraryIds;
  final List<String> autoSaveLibraryIds;
  final String? maskImageId;
  final String? markupImageId;
  /// 局部裁剪重绘区域（非空时表示仅发送裁剪子图给远端，成图后自动本地羽化回贴到原图）
  final InpaintCropRect? inpaintCropRect;
  final List<String> outputImageIds;
  /// 本地透明去背前的原始图片 ID 列表（与 outputImageIds 对应）
  final List<String> transparentOriginalImages;
  /// 流式生成期间收到的中间图 ID 列表（失败时保留供排查/保存）
  final List<String> streamPartialImageIds;
  /// API 返回的原始图片 HTTP URL（便于排查或直接复制）
  final List<String> rawImageUrls;
  /// 已生成但本地下载失败的远端结果，支持单独重试下载
  final List<RemoteImageOutput> remoteOutputs;
  final Map<String, ImageDimensions> imageDimensions;
  final String? partialPreviewImageId;
  final List<String?> revisedPrompts;
  final Map<String, dynamic>? actualParams;
  final List<ImageSearchSource> searchSources;
  final String? error;
  final String? rawErrorPayload;
  final String? rawResponsePayload;
  final bool favorite;
  final List<String> favoriteCollectionIds;
  final AsyncJobInfo? asyncJob;
  final String? agentConversationId;
  final String? agentRoundId;

  const TaskRecord({
    required this.id,
    required this.prompt,
    required this.params,
    required this.status,
    required this.createdAt,
    this.startedAt,
    this.finishedAt,
    this.updatedAt,
    this.elapsedMs,
    this.apiProfileId,
    this.apiProfileName,
    this.apiProvider,
    this.apiModel,
    this.apiMode,
    this.inputImageIds = const [],
    this.inputImageRoles = const [],
    this.inputImageRoleNotes = const [],
    this.referencedLibraryIds = const [],
    this.autoSaveLibraryIds = const [],
    this.maskImageId,
    this.markupImageId,
    this.inpaintCropRect,
    this.outputImageIds = const [],
    this.transparentOriginalImages = const [],
    this.streamPartialImageIds = const [],
    this.rawImageUrls = const [],
    this.remoteOutputs = const [],
    this.imageDimensions = const {},
    this.partialPreviewImageId,
    this.revisedPrompts = const [],
    this.actualParams,
    this.searchSources = const [],
    this.error,
    this.rawErrorPayload,
    this.rawResponsePayload,
    this.favorite = false,
    this.favoriteCollectionIds = const [],
    this.asyncJob,
    this.agentConversationId,
    this.agentRoundId,
  });

  String? get primaryImageId {
    if (outputImageIds.isNotEmpty) return outputImageIds.first;
    return partialPreviewImageId;
  }

  /// 跨端同步 LWW 版本时间戳（优先使用独立 updatedAt，向后兼容旧记录）
  int get syncVersion => updatedAt ?? finishedAt ?? startedAt ?? createdAt;

  TaskRecord copyWith({
    String? prompt,
    TaskParams? params,
    TaskStatus? status,
    int? startedAt,
    int? finishedAt,
    int? updatedAt,
    int? elapsedMs,
    String? apiProfileId,
    String? apiProfileName,
    String? apiProvider,
    String? apiModel,
    String? apiMode,
    List<String>? inputImageIds,
    List<String>? inputImageRoles,
    List<String>? inputImageRoleNotes,
    List<String>? referencedLibraryIds,
    List<String>? autoSaveLibraryIds,
    String? maskImageId,
    String? markupImageId,
    InpaintCropRect? inpaintCropRect,
    List<String>? outputImageIds,
    List<String>? transparentOriginalImages,
    List<String>? streamPartialImageIds,
    List<String>? rawImageUrls,
    List<RemoteImageOutput>? remoteOutputs,
    Map<String, ImageDimensions>? imageDimensions,
    String? partialPreviewImageId,
    bool clearPartialPreview = false,
    List<String?>? revisedPrompts,
    Map<String, dynamic>? actualParams,
    List<ImageSearchSource>? searchSources,
    String? error,
    bool clearError = false,
    String? rawErrorPayload,
    String? rawResponsePayload,
    bool? favorite,
    List<String>? favoriteCollectionIds,
    AsyncJobInfo? asyncJob,
    bool clearAsyncJob = false,
  }) {
    return TaskRecord(
      id: id,
      prompt: prompt ?? this.prompt,
      params: params ?? this.params,
      status: status ?? this.status,
      createdAt: createdAt,
      startedAt: startedAt ?? this.startedAt,
      finishedAt: finishedAt ?? this.finishedAt,
      updatedAt: updatedAt ?? this.updatedAt,
      elapsedMs: elapsedMs ?? this.elapsedMs,
      apiProfileId: apiProfileId ?? this.apiProfileId,
      apiProfileName: apiProfileName ?? this.apiProfileName,
      apiProvider: apiProvider ?? this.apiProvider,
      apiModel: apiModel ?? this.apiModel,
      apiMode: apiMode ?? this.apiMode,
      inputImageIds: inputImageIds ?? this.inputImageIds,
      inputImageRoles: inputImageRoles ?? this.inputImageRoles,
      inputImageRoleNotes: inputImageRoleNotes ?? this.inputImageRoleNotes,
      referencedLibraryIds: referencedLibraryIds ?? this.referencedLibraryIds,
      autoSaveLibraryIds: autoSaveLibraryIds ?? this.autoSaveLibraryIds,
      maskImageId: maskImageId ?? this.maskImageId,
      markupImageId: markupImageId ?? this.markupImageId,
      inpaintCropRect: inpaintCropRect ?? this.inpaintCropRect,
      outputImageIds: outputImageIds ?? this.outputImageIds,
      transparentOriginalImages:
          transparentOriginalImages ?? this.transparentOriginalImages,
      streamPartialImageIds:
          streamPartialImageIds ?? this.streamPartialImageIds,
      rawImageUrls: rawImageUrls ?? this.rawImageUrls,
      remoteOutputs: remoteOutputs ?? this.remoteOutputs,
      imageDimensions: imageDimensions ?? this.imageDimensions,
      partialPreviewImageId: clearPartialPreview
          ? null
          : (partialPreviewImageId ?? this.partialPreviewImageId),
      revisedPrompts: revisedPrompts ?? this.revisedPrompts,
      actualParams: actualParams ?? this.actualParams,
      searchSources: searchSources ?? this.searchSources,
      error: clearError ? null : (error ?? this.error),
      rawErrorPayload: clearError ? null : (rawErrorPayload ?? this.rawErrorPayload),
      rawResponsePayload:
          clearError ? null : (rawResponsePayload ?? this.rawResponsePayload),
      favorite: favorite ?? this.favorite,
      favoriteCollectionIds: favoriteCollectionIds ?? this.favoriteCollectionIds,
      asyncJob: clearAsyncJob ? null : (asyncJob ?? this.asyncJob),
      agentConversationId: agentConversationId,
      agentRoundId: agentRoundId,
    );
  }

  factory TaskRecord.fromJson(Map<String, dynamic> json) {
    final dimsMap = <String, ImageDimensions>{};
    if (json['imageDimensions'] is Map) {
      (json['imageDimensions'] as Map).forEach((k, v) {
        if (v is Map) {
          dimsMap['$k'] = ImageDimensions.fromJson(Map<String, dynamic>.from(v));
        }
      });
    }
    return TaskRecord(
      id: json['id'] as String? ?? '',
      prompt: json['prompt'] as String? ?? '',
      params: json['params'] is Map
          ? TaskParams.fromJson(Map<String, dynamic>.from(json['params'] as Map))
          : const TaskParams(),
      status: TaskStatus.fromString(json['status'] as String?),
      createdAt: (json['createdAt'] as num?)?.toInt() ?? DateTime.now().millisecondsSinceEpoch,
      startedAt: (json['startedAt'] as num?)?.toInt(),
      finishedAt: (json['finishedAt'] as num?)?.toInt(),
      updatedAt: (json['updatedAt'] as num?)?.toInt(),
      elapsedMs: (json['elapsedMs'] as num?)?.toInt(),
      apiProfileId: json['apiProfileId'] as String?,
      apiProfileName: json['apiProfileName'] as String?,
      apiProvider: json['apiProvider'] as String?,
      apiModel: json['apiModel'] as String?,
      apiMode: json['apiMode'] as String?,
      inputImageIds: (json['inputImageIds'] as List?)?.whereType<String>().toList() ?? const [],
      inputImageRoles: (json['inputImageRoles'] as List?)?.whereType<String>().toList() ?? const [],
      inputImageRoleNotes: (json['inputImageRoleNotes'] as List?)?.whereType<String>().toList() ?? const [],
      referencedLibraryIds: (json['referencedLibraryIds'] as List?)?.whereType<String>().toList() ?? const [],
      autoSaveLibraryIds: (json['autoSaveLibraryIds'] as List?)?.whereType<String>().toList() ?? const [],
      maskImageId: json['maskImageId'] as String?,
      markupImageId: json['markupImageId'] as String?,
      inpaintCropRect: json['inpaintCropRect'] is Map
          ? InpaintCropRect.fromJson(
              Map<String, dynamic>.from(json['inpaintCropRect'] as Map),
            )
          : null,
      outputImageIds: (json['outputImageIds'] as List?)?.whereType<String>().toList() ?? const [],
      transparentOriginalImages:
          (json['transparentOriginalImages'] as List?)?.whereType<String>().toList() ?? const [],
      streamPartialImageIds:
          (json['streamPartialImageIds'] as List?)?.whereType<String>().toList() ?? const [],
      rawImageUrls: (json['rawImageUrls'] as List?)?.whereType<String>().toList() ?? const [],
      remoteOutputs: (json['remoteOutputs'] as List?)
              ?.whereType<Map>()
              .map((e) => RemoteImageOutput.fromJson(Map<String, dynamic>.from(e)))
              .toList() ??
          const [],
      imageDimensions: dimsMap,
      partialPreviewImageId: json['partialPreviewImageId'] as String?,
      revisedPrompts: (json['revisedPrompts'] as List?)
              ?.map((e) => e is String ? e : null)
              .toList() ??
          const [],
      actualParams: json['actualParams'] is Map
          ? Map<String, dynamic>.from(json['actualParams'] as Map)
          : null,
      searchSources: (json['searchSources'] as List?)
              ?.whereType<Map>()
              .map((e) => ImageSearchSource.fromJson(Map<String, dynamic>.from(e)))
              .toList() ??
          const [],
      error: json['error'] as String?,
      rawErrorPayload: json['rawErrorPayload'] as String?,
      rawResponsePayload: json['rawResponsePayload'] as String?,
      favorite: json['favorite'] as bool? ?? false,
      favoriteCollectionIds:
          (json['favoriteCollectionIds'] as List?)?.whereType<String>().toList() ?? const [],
      asyncJob: json['asyncJob'] is Map
          ? AsyncJobInfo.fromJson(Map<String, dynamic>.from(json['asyncJob'] as Map))
          : null,
      agentConversationId: json['agentConversationId'] as String?,
      agentRoundId: json['agentRoundId'] as String?,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'prompt': prompt,
        'params': params.toJson(),
        'status': status.name,
        'createdAt': createdAt,
        if (startedAt != null) 'startedAt': startedAt,
        if (finishedAt != null) 'finishedAt': finishedAt,
        if (updatedAt != null) 'updatedAt': updatedAt,
        if (elapsedMs != null) 'elapsedMs': elapsedMs,
        if (apiProfileId != null) 'apiProfileId': apiProfileId,
        if (apiProfileName != null) 'apiProfileName': apiProfileName,
        if (apiProvider != null) 'apiProvider': apiProvider,
        if (apiModel != null) 'apiModel': apiModel,
        if (apiMode != null) 'apiMode': apiMode,
        'inputImageIds': inputImageIds,
        if (inputImageRoles.isNotEmpty) 'inputImageRoles': inputImageRoles,
        if (inputImageRoleNotes.isNotEmpty)
          'inputImageRoleNotes': inputImageRoleNotes,
        if (referencedLibraryIds.isNotEmpty)
          'referencedLibraryIds': referencedLibraryIds,
        if (autoSaveLibraryIds.isNotEmpty)
          'autoSaveLibraryIds': autoSaveLibraryIds,
        if (maskImageId != null) 'maskImageId': maskImageId,
        if (markupImageId != null) 'markupImageId': markupImageId,
        if (inpaintCropRect != null && inpaintCropRect!.isValid)
          'inpaintCropRect': inpaintCropRect!.toJson(),
        'outputImageIds': outputImageIds,
        if (transparentOriginalImages.isNotEmpty)
          'transparentOriginalImages': transparentOriginalImages,
        if (streamPartialImageIds.isNotEmpty)
          'streamPartialImageIds': streamPartialImageIds,
        if (rawImageUrls.isNotEmpty) 'rawImageUrls': rawImageUrls,
        if (remoteOutputs.isNotEmpty)
          'remoteOutputs': remoteOutputs.map((e) => e.toJson()).toList(),
        'imageDimensions': imageDimensions.map((k, v) => MapEntry(k, v.toJson())),
        if (partialPreviewImageId != null) 'partialPreviewImageId': partialPreviewImageId,
        'revisedPrompts': revisedPrompts,
        if (actualParams != null) 'actualParams': actualParams,
        'searchSources': searchSources.map((e) => e.toJson()).toList(),
        if (error != null) 'error': error,
        if (rawErrorPayload != null) 'rawErrorPayload': rawErrorPayload,
        if (rawResponsePayload != null) 'rawResponsePayload': rawResponsePayload,
        'favorite': favorite,
        'favoriteCollectionIds': favoriteCollectionIds,
        if (asyncJob != null) 'asyncJob': asyncJob!.toJson(),
        if (agentConversationId != null) 'agentConversationId': agentConversationId,
        if (agentRoundId != null) 'agentRoundId': agentRoundId,
      };
}

/// 参考图上的坐标评论标注（x/y 为 0~1 归一化比例，兼容 gpt_image_playground）
class ImageComment {
  final double x;
  final double y;
  final String text;

  const ImageComment({
    required this.x,
    required this.y,
    required this.text,
  });

  ImageComment copyWith({double? x, double? y, String? text}) {
    return ImageComment(
      x: (x ?? this.x).clamp(0.0, 1.0),
      y: (y ?? this.y).clamp(0.0, 1.0),
      text: text ?? this.text,
    );
  }

  factory ImageComment.fromJson(Map<String, dynamic> json) {
    return ImageComment(
      x: ((json['x'] as num?)?.toDouble() ?? 0.5).clamp(0.0, 1.0),
      y: ((json['y'] as num?)?.toDouble() ?? 0.5).clamp(0.0, 1.0),
      text: json['text'] as String? ?? '',
    );
  }

  Map<String, dynamic> toJson() => {'x': x, 'y': y, 'text': text};

  /// 将单张参考图上的评论标注格式化为模型可理解的空间修改指令
  static String formatCommentsForPrompt(
    List<List<ImageComment>> perImageComments,
  ) {
    final lines = <String>[];
    for (var imgIdx = 0; imgIdx < perImageComments.length; imgIdx++) {
      final list = perImageComments[imgIdx]
          .where((c) => c.text.trim().isNotEmpty)
          .toList();
      if (list.isEmpty) continue;
      for (var j = 0; j < list.length; j++) {
        final c = list[j];
        final px = (c.x * 100).round();
        final py = (c.y * 100).round();
        lines.add('[image ${imgIdx + 1}] #${j + 1} (x:$px%, y:$py%): ${c.text.trim()}');
      }
    }
    if (lines.isEmpty) return '';
    return 'Image annotations:\n${lines.join('\n')}';
  }
}

/// 首页待提交的参考图草稿
class InputImageDraft {
  final String id;
  final Uint8List bytes;
  final String mimeType;
  final Uint8List? maskPngBytes;
  final InpaintCropRect? inpaintCropRect;
  final Uint8List? markupPngBytes;
  final List<ImageComment> comments;
  final ReferenceImageRole role;
  final String? roleNote;
  final String? sourceAssetId;
  final String? sourceLibraryId;
  final String? sourceLibraryName;
  /// 若该参考图有用户自定义命名，则优先展示此名称
  final String? customLabel;

  const InputImageDraft({
    required this.id,
    required this.bytes,
    this.mimeType = 'image/png',
    this.maskPngBytes,
    this.inpaintCropRect,
    this.markupPngBytes,
    this.comments = const [],
    this.role = ReferenceImageRole.general,
    this.roleNote,
    this.sourceAssetId,
    this.sourceLibraryId,
    this.sourceLibraryName,
    this.customLabel,
  });

  /// 计算参考图在输入框顶部徽章上的可读名称：
  /// 1. 若有自定义图片名称 -> 直接展示自定义名称；
  /// 2. 否则若来自资料库 -> 该资料库仅有 1 张未命名图时展示「资料库名」，2 张及以上时展示「资料库名·1」「资料库名·2」；
  /// 3. 否则退回「图1」「图2」。
  static String displayLabelFor(List<InputImageDraft> drafts, int index) {
    if (index < 0 || index >= drafts.length) return '图${index + 1}';
    final item = drafts[index];
    final custom = item.customLabel?.trim() ?? '';
    if (custom.isNotEmpty) return custom;

    final libName = item.sourceLibraryName?.trim() ?? '';
    if (libName.isNotEmpty) {
      final libKey = (item.sourceLibraryId?.isNotEmpty == true)
          ? item.sourceLibraryId!
          : libName;
      bool sameUnnamedLib(InputImageDraft d) {
        if ((d.customLabel?.trim() ?? '').isNotEmpty) return false;
        final k = (d.sourceLibraryId?.isNotEmpty == true)
            ? d.sourceLibraryId!
            : (d.sourceLibraryName?.trim() ?? '');
        return k == libKey;
      }

      var total = 0;
      var ordinal = 0;
      for (var i = 0; i < drafts.length; i++) {
        if (sameUnnamedLib(drafts[i])) {
          total++;
          if (i == index) ordinal = total;
        }
      }
      if (total <= 1) return libName;
      return '$libName·$ordinal';
    }

    return '图${index + 1}';
  }

  InputImageDraft copyWith({
    Uint8List? bytes,
    String? mimeType,
    Uint8List? maskPngBytes,
    bool clearMask = false,
    InpaintCropRect? inpaintCropRect,
    bool clearInpaintCropRect = false,
    Uint8List? markupPngBytes,
    bool clearMarkup = false,
    List<ImageComment>? comments,
    ReferenceImageRole? role,
    String? roleNote,
    bool clearRoleNote = false,
    String? sourceAssetId,
    String? sourceLibraryId,
    String? sourceLibraryName,
    String? customLabel,
    bool clearCustomLabel = false,
  }) {
    return InputImageDraft(
      id: id,
      bytes: bytes ?? this.bytes,
      mimeType: mimeType ?? this.mimeType,
      maskPngBytes: clearMask ? null : (maskPngBytes ?? this.maskPngBytes),
      inpaintCropRect: (clearMask || clearInpaintCropRect)
          ? null
          : (inpaintCropRect ?? this.inpaintCropRect),
      markupPngBytes: clearMarkup ? null : (markupPngBytes ?? this.markupPngBytes),
      comments: comments ?? this.comments,
      role: role ?? this.role,
      roleNote: clearRoleNote ? null : (roleNote ?? this.roleNote),
      sourceAssetId: sourceAssetId ?? this.sourceAssetId,
      sourceLibraryId: sourceLibraryId ?? this.sourceLibraryId,
      sourceLibraryName: sourceLibraryName ?? this.sourceLibraryName,
      customLabel: clearCustomLabel ? null : (customLabel ?? this.customLabel),
    );
  }
}

class FavoriteCollection {
  final String id;
  final String name;
  final int createdAt;
  final int updatedAt;

  const FavoriteCollection({
    required this.id,
    required this.name,
    required this.createdAt,
    int? updatedAt,
  }) : updatedAt = updatedAt ?? createdAt;

  factory FavoriteCollection.fromJson(Map<String, dynamic> json) {
    final created = (json['createdAt'] as num?)?.toInt() ?? 0;
    return FavoriteCollection(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      createdAt: created,
      updatedAt: (json['updatedAt'] as num?)?.toInt() ?? created,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'createdAt': createdAt,
        'updatedAt': updatedAt,
      };
}
