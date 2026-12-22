import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:uuid/uuid.dart';

import '../../domain/app_strings.dart';
import '../../domain/image_utils.dart';
import '../../domain/model_catalog.dart';
import '../../domain/model_support.dart';
import '../../domain/prompt_mentions.dart';
import '../../domain/size_utils.dart';
import '../../domain/tag_autocomplete_engine.dart';
import '../../models/api_profile.dart';
import '../../models/app_settings.dart';
import '../../models/reference_asset.dart';
import '../../models/task_models.dart';
import '../../services/gallery_saver_service.dart';
import '../../services/image_clipboard_service.dart';
import '../../state/reference_assets_controller.dart';
import '../../state/services_provider.dart';
import '../../state/tasks_controller.dart';
import '../screens/comment_editor_screen.dart';
import '../screens/mask_editor_screen.dart';
import '../screens/outpaint_editor_screen.dart';
import '../screens/reference_assets_sheet.dart';
import '../screens/settings_screen.dart';
import '../screens/sketch_board_screen.dart';
import '../theme/app_theme.dart';
import 'add_image_urls_dialog.dart';
import 'app_toast.dart';

/// 极简紧凑底部绘图输入栏：所有生成参数收纳在统一的参数设置按钮下拉面板内
class ComposerSheet extends ConsumerStatefulWidget {
  const ComposerSheet({super.key});

  @override
  ConsumerState<ComposerSheet> createState() => _ComposerSheetState();
}

class _ComposerSheetState extends ConsumerState<ComposerSheet> {
  static const _uuid = Uuid();
  final MentionTextEditingController _promptCtrl = MentionTextEditingController();
  final FocusNode _promptFocus = FocusNode();
  final ImagePicker _picker = ImagePicker();
  bool _submitting = false;
  AtImageQuery? _activeAtQuery;
  ActiveTagQuery? _activeTagQuery;
  List<TagSuggestion> _tagSuggestions = const [];
  bool _tagLoading = false;

  @override
  void initState() {
    super.initState();
    _promptCtrl.addListener(_onPromptCursorOrTextChanged);
    _promptFocus.addListener(_onPromptFocusChanged);
  }

  void _onPromptFocusChanged() {
    if (_promptFocus.hasFocus) {
      final opts = ref.read(settingsProvider).tagAutocomplete;
      if (opts.enabled && !ref.read(tagAutocompleteServiceProvider).isLoaded) {
        _ensureTagEngineLoaded();
      }
    } else if (_tagSuggestions.isNotEmpty) {
      setState(() {
        _activeTagQuery = null;
        _tagSuggestions = const [];
      });
    }
  }

  Future<void> _ensureTagEngineLoaded() async {
    if (_tagLoading) return;
    _tagLoading = true;
    try {
      await ref.read(tagAutocompleteServiceProvider).ensureLoaded();
      if (mounted) {
        _updateTagSuggestions();
      }
    } catch (_) {
    } finally {
      _tagLoading = false;
    }
  }

  void _onPromptCursorOrTextChanged() {
    _updateAtMentionQuery();
    _updateTagSuggestions();
  }

  void _updateAtMentionQuery() {
    final count = ref.read(composerProvider).inputImages.length;
    final sel = _promptCtrl.selection;
    final cursor = sel.isValid && sel.isCollapsed ? sel.baseOffset : -1;
    final next = cursor >= 0
        ? PromptImageMentions.getAtImageQuery(_promptCtrl.text, cursor, count)
        : null;
    if (next?.start != _activeAtQuery?.start || next?.query != _activeAtQuery?.query) {
      setState(() => _activeAtQuery = next);
    }
  }

  void _updateTagSuggestions() {
    final opts = ref.read(settingsProvider).tagAutocomplete;
    if (!opts.enabled || !_promptFocus.hasFocus || _activeAtQuery != null) {
      if (_tagSuggestions.isNotEmpty || _activeTagQuery != null) {
        setState(() {
          _activeTagQuery = null;
          _tagSuggestions = const [];
        });
      }
      return;
    }
    final sel = _promptCtrl.selection;
    final cursor = sel.isValid && sel.isCollapsed ? sel.baseOffset : -1;
    if (cursor <= 0) {
      if (_tagSuggestions.isNotEmpty || _activeTagQuery != null) {
        setState(() {
          _activeTagQuery = null;
          _tagSuggestions = const [];
        });
      }
      return;
    }
    final query = TagAutocompleteEngine.extractQueryAtCursor(
      _promptCtrl.text,
      cursor,
      minQueryLength: opts.minQueryLength,
    );
    if (query == null) {
      if (_tagSuggestions.isNotEmpty || _activeTagQuery != null) {
        setState(() {
          _activeTagQuery = null;
          _tagSuggestions = const [];
        });
      }
      return;
    }
    final svc = ref.read(tagAutocompleteServiceProvider);
    if (!svc.isLoaded) {
      _ensureTagEngineLoaded();
      return;
    }
    final results = svc.search(
      query,
      fullPrompt: _promptCtrl.text,
      options: opts,
    );
    setState(() {
      _activeTagQuery = query;
      _tagSuggestions = results;
    });
  }

  void _applyTagSuggestion(TagSuggestion suggestion) {
    final query = _activeTagQuery;
    if (query == null) return;
    final opts = ref.read(settingsProvider).tagAutocomplete;
    final applied = TagAutocompleteEngine.applySuggestion(
      text: _promptCtrl.text,
      query: query,
      suggestion: suggestion,
      options: opts,
    );
    _promptCtrl.value = TextEditingValue(
      text: applied.text,
      selection: TextSelection.collapsed(offset: applied.cursor),
    );
    ref.read(composerProvider.notifier).setPrompt(applied.text);
    ref.read(tagAutocompleteServiceProvider).recordUse(suggestion);
    setState(() {
      _activeTagQuery = null;
      _tagSuggestions = const [];
    });
    _promptFocus.requestFocus();
  }

  void _insertAtMention(int imageIndex) {
    final text = _promptCtrl.text;
    final sel = _promptCtrl.selection;
    final cursor = sel.isValid ? sel.extentOffset : text.length;
    final query = _activeAtQuery;
    final res = query != null
        ? PromptImageMentions.insertMention(text, query.start, cursor, imageIndex)
        : PromptImageMentions.insertMention(
            text,
            sel.isValid ? sel.start : text.length,
            sel.isValid ? sel.end : text.length,
            imageIndex,
          );
    _promptCtrl.value = TextEditingValue(
      text: res.text,
      selection: TextSelection.collapsed(offset: res.cursor),
    );
    ref.read(composerProvider.notifier).setPrompt(res.text);
    setState(() => _activeAtQuery = null);
    _promptFocus.requestFocus();
  }

  @override
  void dispose() {
    _promptCtrl.removeListener(_onPromptCursorOrTextChanged);
    _promptFocus.removeListener(_onPromptFocusChanged);
    _promptCtrl.dispose();
    _promptFocus.dispose();
    super.dispose();
  }

  Future<void> _pasteImageFromClipboard() async {
    if (!ImageClipboardService.supportsPasteImage) return;
    final bytes = await ImageClipboardService.readImageBytesFromClipboard();
    if (!mounted) return;
    if (bytes == null || bytes.isEmpty) {
      AppToast.info(context, '剪贴板中未检测到图片或图片文件');
      return;
    }
    ref.read(composerProvider.notifier).addInputImage(
          InputImageDraft(
            id: _uuid.v4(),
            bytes: bytes,
            mimeType: ImageUtils.detectMimeFromBytes(bytes),
          ),
        );
    AppToast.success(
      context,
      '已从剪贴板粘贴参考图',
      icon: Icons.content_paste_rounded,
    );
  }

  Future<void> _pickImages(ImageSource source) async {
    try {
      if (source == ImageSource.gallery) {
        final files = await _picker.pickMultiImage();
        for (final f in files) {
          final bytes = await f.readAsBytes();
          ref.read(composerProvider.notifier).addInputImage(
                InputImageDraft(
                  id: _uuid.v4(),
                  bytes: bytes,
                  mimeType: ImageUtils.detectMimeFromBytes(bytes),
                ),
              );
        }
      } else {
        final f = await _picker.pickImage(source: ImageSource.camera);
        if (f != null) {
          final bytes = await f.readAsBytes();
          ref.read(composerProvider.notifier).addInputImage(
                InputImageDraft(
                  id: _uuid.v4(),
                  bytes: bytes,
                  mimeType: ImageUtils.detectMimeFromBytes(bytes),
                ),
              );
        }
      }
    } catch (e) {
      if (mounted) {
        AppToast.error(context, '选择图片失败：$e');
      }
    }
  }

  Future<void> _openPromptHistorySheet() async {
    final history = ref.read(tasksProvider).promptHistory;
    if (history.isEmpty) {
      AppToast.info(context, '暂无历史提示词记录');
      return;
    }
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: const BoxConstraints(maxWidth: 820),
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.65,
        maxChildSize: 0.9,
        builder: (_, sc) => Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: Row(
                children: [
                  Text(
                    '历史提示词 (${history.length})',
                    style: Theme.of(ctx)
                        .textTheme
                        .titleMedium
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  const Spacer(),
                  IconButton(
                    icon: const Icon(Icons.close_rounded, size: 20),
                    onPressed: () => Navigator.of(ctx).pop(),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: ListView.separated(
                controller: sc,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                itemCount: history.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (_, idx) {
                  final text = history[idx];
                  return ListTile(
                    dense: true,
                    title: Text(
                      text,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13),
                    ),
                    trailing: const Icon(Icons.north_west_rounded, size: 16),
                    onTap: () {
                      ref.read(composerProvider.notifier).setPrompt(text);
                      Navigator.of(ctx).pop();
                      AppToast.success(context, '已填入历史提示词');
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

  Future<void> _openBlankSketch() async {
    final result = await Navigator.of(context).push<SketchExportResult>(
      MaterialPageRoute(builder: (_) => const SketchBoardScreen()),
    );
    if (result != null) {
      ref.read(composerProvider.notifier).addInputImage(
            InputImageDraft(
              id: _uuid.v4(),
              bytes: result.compositePng,
              mimeType: 'image/png',
            ),
          );
    }
  }

  Future<void> _openAddImageUrlsDialog() async {
    final composer = ref.read(composerProvider);
    final remaining = 16 - composer.inputImages.length;
    if (remaining <= 0) {
      AppToast.info(context, '最多支持添加 16 张参考图');
      return;
    }
    final existingHashes = composer.inputImages
        .map((e) => ImageUtils.sha256Hex(e.bytes))
        .toSet();
    await AddImageUrlsDialog.show(
      context,
      maxRemaining: remaining,
      existingHashes: existingHashes,
      onImageAdded: (draft) {
        ref.read(composerProvider.notifier).addInputImage(draft);
      },
    );
  }

  Future<void> _openMaskEditor(InputImageDraft draft) async {
    final result = await Navigator.of(context).push<dynamic>(
      MaterialPageRoute(
        builder: (_) => MaskEditorScreen(
          baseImageBytes: draft.bytes,
          initialCropRect: draft.inpaintCropRect,
        ),
      ),
    );
    if (result is MaskExportResult) {
      ref.read(composerProvider.notifier).updateInputImage(
            draft.copyWith(
              maskPngBytes: result.maskPngBytes,
              inpaintCropRect: result.cropRect,
              clearInpaintCropRect: result.cropRect == null,
            ),
          );
      if (mounted && result.cropRect != null) {
        AppToast.success(
          context,
          '已启用局部裁剪重绘：仅发送 ${result.cropRect!.width}×${result.cropRect!.height} 区域，成图自动回贴原图',
          icon: Icons.crop_rounded,
        );
      }
    } else if (result is Uint8List) {
      ref.read(composerProvider.notifier).updateInputImage(
            draft.copyWith(maskPngBytes: result, clearInpaintCropRect: true),
          );
    }
  }

  Future<void> _openSketchEditor(InputImageDraft draft) async {
    final res = await Navigator.of(context).push<SketchExportResult>(
      MaterialPageRoute(
        builder: (_) => SketchBoardScreen(baseImageBytes: draft.bytes),
      ),
    );
    if (res != null) {
      ref.read(composerProvider.notifier).updateInputImage(
            draft.copyWith(
              bytes: res.compositePng,
              markupPngBytes: res.transparentMarkupPng,
            ),
          );
    }
  }

  Future<void> _openOutpaintEditor(InputImageDraft draft) async {
    final res = await Navigator.of(context).push<OutpaintExportResult>(
      MaterialPageRoute(
        builder: (_) => OutpaintEditorScreen(baseImageBytes: draft.bytes),
      ),
    );
    if (res != null && mounted) {
      ref.read(composerProvider.notifier).updateInputImage(
            draft.copyWith(
              bytes: res.expandedImagePng,
              mimeType: 'image/png',
              maskPngBytes: res.maskPng,
            ),
          );
      if (res.suggestedAspectRatio != null) {
        final cur = ref.read(composerProvider).params;
        ref.read(composerProvider.notifier).updateParams(
              cur.copyWith(aspectRatio: res.suggestedAspectRatio),
            );
      }
      if (ref.read(composerProvider).prompt.trim().isEmpty) {
        ref.read(composerProvider.notifier).setPrompt(
              '自然无缝地向外扩展画面边缘，保持原图风格、光影与透视完全一致',
            );
      }
      AppToast.success(
        context,
        '已应用扩图画布与遮罩 (${res.width}×${res.height})',
        icon: Icons.open_in_full_rounded,
      );
    }
  }

  Future<void> _handleReferenceTap(InputImageDraft draft, int index) async {
    final action = ref.read(settingsProvider).referenceImageEditAction;
    switch (action) {
      case ReferenceImageEditAction.sketch:
        await _openSketchEditor(draft);
        return;
      case ReferenceImageEditAction.mask:
        await _openMaskEditor(draft);
        return;
      case ReferenceImageEditAction.ask:
        await _showReferenceActions(draft, index);
        return;
    }
  }

  Future<void> _showReferenceActions(InputImageDraft draft, int index) async {
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(ctx).height * 0.88,
        ),
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
            ListTile(
              leading: const Icon(Icons.alternate_email_rounded),
              title: Text('在提示词中引用 ${PromptImageMentions.labelFor(index)}'),
              subtitle: const Text('插入参考图标记，发送时自动转换为模型可识别的 [image N]'),
              onTap: () {
                Navigator.of(ctx).pop();
                _insertAtMention(index);
              },
            ),
            ListTile(
              leading: Icon(draft.role.icon),
              title: Text('设置参考角色分工（当前：${draft.role.labelZh}）'),
              subtitle: Text(
                draft.roleNote != null && draft.roleNote!.isNotEmpty
                    ? draft.roleNote!
                    : '指定此图作为主体、画风、场景、构图或配色参考',
              ),
              onTap: () async {
                Navigator.of(ctx).pop();
                final picked = await ReferenceAssetsSheet.showRolePickerDialog(
                  context,
                  currentRole: draft.role,
                  currentNote: draft.roleNote,
                );
                if (picked != null && mounted) {
                  ref.read(composerProvider.notifier).updateInputImage(
                        draft.copyWith(
                          role: picked.role,
                          roleNote: picked.note,
                          clearRoleNote: picked.note == null,
                        ),
                      );
                  AppToast.success(context, '已设为「${picked.role.labelZh}」');
                }
              },
            ),
            ListTile(
              leading: const Icon(Icons.open_in_full_rounded),
              title: const Text('可视化扩图 (Outpaint)'),
              subtitle: const Text('向外扩展画幅边缘并自动生成无缝重绘遮罩'),
              onTap: () async {
                Navigator.of(ctx).pop();
                await _openOutpaintEditor(draft);
              },
            ),
            ListTile(
              leading: const Icon(Icons.collections_bookmark_outlined),
              title: const Text('存入角色 / 风格资产库'),
              subtitle: const Text('保存以便多轮创作一键挂载，免重复选图与上传'),
              onTap: () async {
                Navigator.of(ctx).pop();
                final saved = await ReferenceAssetsSheet.showSaveAssetDialog(
                  context,
                  ref,
                  bytes: draft.bytes,
                  mimeType: draft.mimeType,
                  initialRole: draft.role,
                  initialNote: draft.roleNote,
                  suggestedName: draft.sourceLibraryName ?? '参考图 ${index + 1}',
                );
                if (saved != null && mounted) {
                  AppToast.success(context, '已存入资产库：${saved.name}');
                }
              },
            ),
            ListTile(
              leading: const Icon(Icons.auto_fix_high_rounded),
              title: Text(draft.maskPngBytes != null ? '重新编辑局部遮罩' : '绘制局部遮罩 (Mask)'),
              subtitle: Text(
                draft.inpaintCropRect != null
                    ? '已启用局部裁剪发送 (${draft.inpaintCropRect!.width}×${draft.inpaintCropRect!.height})，框外不上传'
                    : '涂抹重绘区，可开启「仅发送裁剪区」本地无损回贴',
              ),
              onTap: () async {
                Navigator.of(ctx).pop();
                await _openMaskEditor(draft);
              },
            ),
            ListTile(
              leading: const Icon(Icons.draw_rounded),
              title: Text(draft.markupPngBytes != null ? '重新画板标注' : '画板标注 (Sketch)'),
              subtitle: const Text('在参考图上涂鸦或圈选修改说明'),
              onTap: () async {
                Navigator.of(ctx).pop();
                await _openSketchEditor(draft);
              },
            ),
            ListTile(
              leading: const Icon(Icons.pin_drop_outlined),
              title: Text(
                draft.comments.isNotEmpty
                    ? '编辑坐标评论标注 (${draft.comments.length}条)'
                    : '坐标评论标注 (Pin)',
              ),
              subtitle: const Text('在参考图指定坐标打点写修改意见，自动拼入提示词'),
              onTap: () async {
                Navigator.of(ctx).pop();
                final comments = await Navigator.of(context).push<List<ImageComment>>(
                  MaterialPageRoute(
                    builder: (_) => CommentEditorScreen(
                      imageBytes: draft.bytes,
                      initialComments: draft.comments,
                    ),
                  ),
                );
                if (comments != null) {
                  ref.read(composerProvider.notifier).updateInputImage(
                        draft.copyWith(comments: comments),
                      );
                }
              },
            ),
            ListTile(
              leading: const Icon(Icons.copy_rounded),
              title: const Text('复制参考图到剪贴板'),
              onTap: () async {
                Navigator.of(ctx).pop();
                final ok = await ImageClipboardService.copyImageBytes(
                  draft.bytes,
                  mimeType: draft.mimeType,
                );
                if (mounted) {
                  if (ok) {
                    AppToast.success(context, '参考图已复制到剪贴板');
                  } else {
                    AppToast.info(context, '当前平台暂不支持直接复制图片到剪贴板');
                  }
                }
              },
            ),
            if (draft.maskPngBytes != null ||
                draft.markupPngBytes != null ||
                draft.comments.isNotEmpty)
              ListTile(
                leading: const Icon(Icons.layers_clear_rounded),
                title: const Text('清除遮罩、画板与评论标注'),
                onTap: () {
                  Navigator.of(ctx).pop();
                  ref.read(composerProvider.notifier).updateInputImage(
                        draft.copyWith(
                          clearMask: true,
                          clearMarkup: true,
                          comments: const [],
                        ),
                      );
                },
              ),
            ListTile(
              leading: Icon(Icons.delete_outline_rounded,
                  color: Theme.of(context).colorScheme.error),
              title: Text('移除此参考图',
                  style: TextStyle(color: Theme.of(context).colorScheme.error)),
              onTap: () {
                Navigator.of(ctx).pop();
                ref.read(composerProvider.notifier).removeInputImage(draft.id);
              },
            ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _submit() async {
    if (_submitting) return;
    final settings = ref.read(settingsProvider);
    final profile = settings.activeProfile;
    if (profile.apiKey.trim().isEmpty) {
      AppToast.info(
        context,
        '请先在设置中填写 API Key',
        actionLabel: '去设置',
        onAction: () => Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => const SettingsScreen()),
        ),
      );
      return;
    }

    setState(() => _submitting = true);
    try {
      await ref.read(tasksProvider.notifier).submitFromComposer();
      if (ref.read(settingsProvider).clearInputAfterSubmit) {
        _promptCtrl.clear();
      }
    } catch (e) {
      if (mounted) {
        AppToast.error(context, '$e');
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  /// 统一绘图参数面板：集中管理模型/服务商、尺寸/比例、质量、数量、格式、背景、审核、思考等级与搜索开关，
  /// 修改在草稿中生效，需点击「保存设置」确认落盘
  Future<void> _openGenerationSettingsMenu() async {
    var draftParams = ref.read(composerProvider).params;

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: const BoxConstraints(maxWidth: 820),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => Consumer(
          builder: (ctx, modalRef, _) {
            final settings = modalRef.watch(settingsProvider);
            final composerSnapshot = modalRef.watch(composerProvider);
            final profile = (composerSnapshot.tempProfileId != null
                    ? settings.profileById(composerSnapshot.tempProfileId)
                    : null) ??
                settings.activeProfile;
            final activeModel = composerSnapshot.tempModel ?? profile.activeModel;
            final customDef = settings.customProviderById(profile.provider);
            final caps = ModelCatalog.capabilitiesFor(
              profile,
              activeModel,
              customDef,
              draftParams,
              composerSnapshot.inputImages.length,
              composerSnapshot.inputImages.any((e) => e.maskPngBytes != null),
            );
            final params = draftParams;
            final theme = Theme.of(ctx);

            void updateDraft(TaskParams next) {
              setModalState(() => draftParams = next);
            }

            return DraggableScrollableSheet(
              expand: false,
              initialChildSize: 0.74,
              minChildSize: 0.45,
              maxChildSize: 0.92,
              builder: (_, sc) => ListView(
                controller: sc,
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 24),
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      margin: const EdgeInsets.only(bottom: 12),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.35),
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                  ),
                  Row(
                    children: [
                      Text(
                        '绘图参数设置',
                        style: theme.textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      const Spacer(),
                      TextButton.icon(
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: () {
                          Navigator.of(ctx).pop();
                          Navigator.of(context).push(
                            MaterialPageRoute(builder: (_) => const SettingsScreen()),
                          );
                        },
                        icon: const Icon(Icons.settings_outlined, size: 16),
                        label: const Text('管理服务商', maxLines: 1, softWrap: false),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),

                  // 1. 模型与配置下拉选择
                  _SettingLabel('模型与配置'),
                  const SizedBox(height: 6),
                  InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () => _pickModelSubSheet(ctx),
                    child: Container(
                      padding:
                          const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: theme.dividerColor),
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: AppTheme.providerColor(profile.provider),
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  profile.activeModel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w600, fontSize: 13.5),
                                ),
                                Text(
                                  '${profile.name} (${profile.provider})',
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const Icon(Icons.keyboard_arrow_down_rounded, size: 18),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),

                  // 2. 尺寸 / 比例与分辨率
                  _SettingLabel(
                    caps.sizeMode == ImageSizeMode.aspectRatio ? '画面比例与分辨率' : '图像尺寸',
                  ),
                  const SizedBox(height: 6),
                  if (caps.sizeMode == ImageSizeMode.aspectRatio) ...[
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final r in caps.aspectRatios)
                          ChoiceChip(
                            label: Text(r),
                            selected: (params.aspectRatio ?? 'auto') == r,
                            onSelected: (_) =>
                                updateDraft(params.copyWith(aspectRatio: r)),
                          ),
                      ],
                    ),
                    if (caps.resolutions.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          ChoiceChip(
                            label: const Text('默认分辨率'),
                            selected: params.resolution == null,
                            onSelected: (_) =>
                                updateDraft(params.copyWith(clearResolution: true)),
                          ),
                          for (final res in caps.resolutions)
                            ChoiceChip(
                              label: Text(res),
                              selected: params.resolution == res,
                              onSelected: (_) =>
                                  updateDraft(params.copyWith(resolution: res)),
                            ),
                        ],
                      ),
                    ],
                  ] else ...[
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final preset in const [
                          'auto',
                          '1024x1024',
                          '1024x1536',
                          '1536x1024',
                          '1360x768',
                          '768x1360',
                          '2048x2048',
                        ])
                          ChoiceChip(
                            label: Text(preset),
                            selected: params.size == preset,
                            onSelected: (_) =>
                                updateDraft(params.copyWith(size: preset)),
                          ),
                        ActionChip(
                          avatar: const Icon(Icons.aspect_ratio_rounded, size: 15),
                          label: Text(
                            const [
                              'auto',
                              '1024x1024',
                              '1024x1536',
                              '1536x1024',
                              '1360x768',
                              '768x1360',
                              '2048x2048',
                            ].contains(params.size)
                                ? '自定义 W×H'
                                : '自定义 ${params.size}',
                          ),
                          onPressed: () => _openCustomSizeDialog(
                            ctx,
                            params,
                            isSeedream: caps.sizeMode == ImageSizeMode.seedream,
                            onApply: updateDraft,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final tier in caps.resolutions)
                          for (final ratio in const ['1:1', '2:3', '3:2', '16:9', '9:16'])
                            ActionChip(
                              label: Text('$tier $ratio',
                                  style: const TextStyle(fontSize: 11.5)),
                              visualDensity: VisualDensity.compact,
                              onPressed: () {
                                final px = SizeUtils.calculateSizeFromTierAndRatio(
                                  tier,
                                  ratio,
                                  seedream: caps.sizeMode == ImageSizeMode.seedream,
                                );
                                if (px != null) {
                                  updateDraft(params.copyWith(size: px));
                                }
                              },
                            ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 14),

                  // 3. 质量、数量、格式、背景、审核、安全容忍度、压缩率、复杂度、思考、GIF（自适应网格）
                  _SettingLabel('基础与高级参数'),
                  const SizedBox(height: 8),
                  LayoutBuilder(
                    builder: (_, constraints) {
                      final cols = constraints.maxWidth >= 520 ? 3 : 2;
                      final itemWidth = (constraints.maxWidth - (cols - 1) * 8) / cols;
                      final supportsComp = caps.supportsCompression &&
                          (params.outputFormat == 'jpeg' || params.outputFormat == 'webp');
                      final compressionValue = params.outputCompression == null
                          ? 'auto'
                          : '${params.outputCompression}';
                      final compressionOptions = <String>[
                        'auto',
                        '100',
                        '95',
                        '90',
                        '85',
                        '80',
                        '70',
                        '60',
                        '50',
                        '30',
                        if (params.outputCompression != null &&
                            !const ['100', '95', '90', '85', '80', '70', '60', '50', '30']
                                .contains(compressionValue))
                          compressionValue,
                      ];
                      final gifDurationOptions = <String>[
                        '50',
                        '100',
                        '150',
                        '200',
                        '300',
                        '500',
                        '1000',
                        if (!const ['50', '100', '150', '200', '300', '500', '1000']
                            .contains('${params.frameDurationMs}'))
                          '${params.frameDurationMs}',
                      ];

                      final dropdowns = <Widget>[
                        if (caps.supportsQuality)
                          _MenuDropdown(
                            prefix: '质量',
                            value: caps.qualityOptions.contains(params.quality)
                                ? params.quality
                                : 'auto',
                            items: caps.qualityOptions,
                            onChanged: (v) =>
                                updateDraft(params.copyWith(quality: v)),
                          ),
                        _MenuDropdown(
                          prefix: '数量',
                          value: '${params.n}',
                          items: const ['1', '2', '3', '4', '5', '6', '7', '8', '9', '10'],
                          onChanged: (v) =>
                              updateDraft(params.copyWith(n: int.tryParse(v) ?? 1)),
                        ),
                        if (caps.supportsOutputFormat)
                          _MenuDropdown(
                            prefix: '格式',
                            value: caps.outputFormats.contains(params.outputFormat)
                                ? params.outputFormat
                                : caps.outputFormats.first,
                            items: caps.outputFormats,
                            labelBuilder: (v) => v == 'webp' ? 'WebP' : v.toUpperCase(),
                            onChanged: (v) =>
                                updateDraft(params.copyWith(outputFormat: v)),
                          ),
                        if (caps.supportsBackground)
                          _MenuDropdown(
                            prefix: '背景',
                            value: params.background,
                            items: const ['auto', 'transparent', 'opaque'],
                            labelBuilder: (v) => switch (v) {
                              'auto' => '自动',
                              'transparent' => '透明',
                              'opaque' => '不透明',
                              _ => v,
                            },
                            onChanged: (v) =>
                                updateDraft(params.copyWith(background: v)),
                          ),
                        if (caps.supportsModeration)
                          _MenuDropdown(
                            prefix: '审核',
                            value: const ['auto', 'low'].contains(params.moderation)
                                ? params.moderation
                                : 'auto',
                            items: const ['auto', 'low'],
                            labelBuilder: (v) => v == 'low' ? '宽松 (low)' : '自动 (auto)',
                            onChanged: (v) =>
                                updateDraft(params.copyWith(moderation: v)),
                          ),
                        if (caps.supportsSafetyTolerance)
                          _MenuDropdown(
                            prefix: '安全',
                            value: params.safetyTolerance ?? 'auto',
                            items: const ['auto', '1', '2', '3', '4', '5', '6'],
                            labelBuilder: (v) => switch (v) {
                              'auto' => '默认 (4)',
                              '1' => '1 (最严)',
                              '6' => '6 (最宽)',
                              _ => v,
                            },
                            onChanged: (v) => updateDraft(
                              v == 'auto'
                                  ? params.copyWith(clearSafetyTolerance: true)
                                  : params.copyWith(safetyTolerance: v),
                            ),
                          ),
                        if (supportsComp)
                          _MenuDropdown(
                            prefix: '压缩',
                            value: compressionValue,
                            items: compressionOptions,
                            labelBuilder: (v) => v == 'auto' ? '默认' : '$v%',
                            onChanged: (v) => updateDraft(
                              v == 'auto'
                                  ? params.copyWith(clearOutputCompression: true)
                                  : params.copyWith(outputCompression: int.tryParse(v)),
                            ),
                          ),
                        if (caps.supportsComplexity)
                          _MenuDropdown(
                            prefix: '复杂度',
                            value: params.complexity,
                            items: const ['auto', 'low', 'medium', 'high'],
                            onChanged: (v) =>
                                updateDraft(params.copyWith(complexity: v)),
                          ),
                        if (caps.supportsThinkingLevel)
                          _MenuDropdown(
                            prefix: '思考',
                            value: params.thinkingLevel ?? 'auto',
                            items: const ['auto', 'minimal', 'low', 'medium', 'high'],
                            onChanged: (v) =>
                                updateDraft(params.copyWith(thinkingLevel: v)),
                          ),
                        if (params.outputFormat == 'gif') ...[
                          _MenuDropdown(
                            prefix: '帧数',
                            value: '${params.frameCount}',
                            items: [for (var i = 2; i <= 16; i++) '$i'],
                            labelBuilder: (v) => '$v 帧',
                            onChanged: (v) =>
                                updateDraft(params.copyWith(frameCount: int.tryParse(v))),
                          ),
                          _MenuDropdown(
                            prefix: '帧时长',
                            value: '${params.frameDurationMs}',
                            items: gifDurationOptions,
                            labelBuilder: (v) => '${v}ms',
                            onChanged: (v) => updateDraft(
                              params.copyWith(frameDurationMs: int.tryParse(v)),
                            ),
                          ),
                        ],
                      ];
                      return Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final child in dropdowns)
                            SizedBox(width: itemWidth, child: child),
                        ],
                      );
                    },
                  ),

                  if (caps.supportsGoogleSearch ||
                      caps.supportsImageSearch ||
                      caps.supportsWatermark ||
                      !caps.supportsBackground) ...[
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        if (!caps.supportsBackground)
                          FilterChip(
                            label: const Text('透明背景（本地去底）'),
                            selected: params.transparentOutput,
                            onSelected: (v) => updateDraft(
                              params.copyWith(
                                transparentOutput: v,
                                background: v ? 'transparent' : 'auto',
                              ),
                            ),
                          ),
                        if (caps.supportsGoogleSearch)
                          FilterChip(
                            label: const Text('联网搜索'),
                            selected: params.googleSearch,
                            onSelected: (v) =>
                                updateDraft(params.copyWith(googleSearch: v)),
                          ),
                        if (caps.supportsImageSearch)
                          FilterChip(
                            label: const Text('图片搜索'),
                            selected: params.imageSearch,
                            onSelected: (v) =>
                                updateDraft(params.copyWith(imageSearch: v)),
                          ),
                        if (caps.supportsWatermark)
                          FilterChip(
                            label: const Text('去除水印'),
                            selected: !(params.watermark ?? false),
                            onSelected: (v) =>
                                updateDraft(params.copyWith(watermark: !v)),
                          ),
                      ],
                    ),
                  ],

                  // 4. 批量提示词执行控制（开启批量模式时在参数面板快捷调节）
                  if (settings.batchPromptEnabled) ...[
                    const SizedBox(height: 14),
                    _SettingLabel('批量提示词执行策略'),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        ChoiceChip(
                          label: const Text('排队逐条执行'),
                          selected: !settings.batchConcurrent,
                          onSelected: (_) => modalRef
                              .read(settingsProvider.notifier)
                              .updateSettings(settings.copyWith(batchConcurrent: false)),
                        ),
                        ChoiceChip(
                          label: const Text('并发执行'),
                          selected: settings.batchConcurrent,
                          onSelected: (_) => modalRef
                              .read(settingsProvider.notifier)
                              .updateSettings(settings.copyWith(batchConcurrent: true)),
                        ),
                        if (settings.batchConcurrent) ...[
                          FilterChip(
                            label: Text(
                              settings.batchConcurrencyLimited
                                  ? '限并发 (${settings.batchConcurrency})'
                                  : '不限并发',
                            ),
                            selected: settings.batchConcurrencyLimited,
                            onSelected: (v) => modalRef
                                .read(settingsProvider.notifier)
                                .updateSettings(
                                  settings.copyWith(batchConcurrencyLimited: v),
                                ),
                          ),
                          if (settings.batchConcurrencyLimited)
                            for (final c in const [2, 3, 4, 6])
                              ChoiceChip(
                                label: Text('$c 并发'),
                                selected: settings.batchConcurrency == c,
                                onSelected: (_) => modalRef
                                    .read(settingsProvider.notifier)
                                    .updateSettings(
                                      settings.copyWith(batchConcurrency: c),
                                    ),
                              ),
                        ],
                      ],
                    ),
                  ],

                  const SizedBox(height: 18),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () {
                            updateDraft(const TaskParams());
                            AppToast.info(ctx, '已重置为默认参数，点击保存生效');
                          },
                          child: const Text('重置默认', maxLines: 1, softWrap: false),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        flex: 2,
                        child: FilledButton.icon(
                          onPressed: () {
                            modalRef
                                .read(composerProvider.notifier)
                                .updateParams(draftParams);
                            AppToast.success(ctx, '绘图参数已保存');
                            Navigator.of(ctx).pop();
                          },
                          icon: const Icon(Icons.check_rounded, size: 17),
                          label: const Text('保存设置', maxLines: 1, softWrap: false),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Future<void> _openCustomSizeDialog(
    BuildContext parentContext,
    TaskParams params, {
    required bool isSeedream,
    required ValueChanged<TaskParams> onApply,
  }) async {
    final dims = SizeUtils.parseDimensions(params.size);
    final wCtrl = TextEditingController(text: '${dims?.width ?? 1024}');
    final hCtrl = TextEditingController(text: '${dims?.height ?? 1024}');
    await showDialog(
      context: parentContext,
      builder: (ctx) => AlertDialog(
        title: const Text('自定义像素尺寸'),
        content: Row(
          children: [
            Expanded(
              child: TextField(
                controller: wCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: '宽 (px)'),
              ),
            ),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 10),
              child: Text('×', style: TextStyle(fontSize: 18)),
            ),
            Expanded(
              child: TextField(
                controller: hCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: '高 (px)'),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              final w = int.tryParse(wCtrl.text.trim()) ?? 1024;
              final h = int.tryParse(hCtrl.text.trim()) ?? 1024;
              final raw = '${w.clamp(256, 4096)}x${h.clamp(256, 4096)}';
              final resolved = isSeedream ? raw : SizeUtils.normalizeImageSize(raw);
              onApply(params.copyWith(size: resolved));
              Navigator.of(ctx).pop();
            },
            child: const Text('确定'),
          ),
        ],
      ),
    );
    wCtrl.dispose();
    hCtrl.dispose();
  }

  Future<void> _pickModelSubSheet(BuildContext parentContext) async {
    final settings = ref.read(settingsProvider);
    final isEnglish = AppStrings.of(parentContext, settings.language).isEnglish;
    var query = '';
    await showModalBottomSheet(
      context: parentContext,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) {
          final kw = query.trim().toLowerCase();
          final visibleProfiles = settings.profiles.where((e) => e.showInModelList).toList();
          final theme = Theme.of(ctx);

          return SafeArea(
            child: DraggableScrollableSheet(
              expand: false,
              initialChildSize: 0.72,
              maxChildSize: 0.92,
              builder: (_, sc) => Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                    child: Row(
                      children: [
                        Text(
                          isEnglish ? 'Select Model & Profile' : '切换模型与配置',
                          style: theme.textTheme.titleMedium
                              ?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        const Spacer(),
                        IconButton(
                          icon: const Icon(Icons.close_rounded, size: 20),
                          onPressed: () => Navigator.of(ctx).pop(),
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: TextField(
                      autofocus: false,
                      onChanged: (v) => setModalState(() => query = v),
                      decoration: InputDecoration(
                        hintText: isEnglish
                            ? 'Search model, profile or provider...'
                            : '搜索模型、配置名或服务商…',
                        prefixIcon: const Icon(Icons.search_rounded, size: 18),
                        isDense: true,
                        suffixIcon: query.isNotEmpty
                            ? IconButton(
                                icon: const Icon(Icons.clear_rounded, size: 16),
                                onPressed: () => setModalState(() => query = ''),
                              )
                            : null,
                      ),
                    ),
                  ),
                  const Divider(height: 1),
                  Expanded(
                    child: ListView(
                      controller: sc,
                      padding: const EdgeInsets.fromLTRB(16, 6, 16, 20),
                      children: [
                        for (final p in visibleProfiles) ...() {
                          final providerLabel = BuiltInProviders.displayName(
                            p.provider,
                            isEnglish: isEnglish,
                          );
                          final groupMatched = kw.isEmpty ||
                              p.name.toLowerCase().contains(kw) ||
                              p.provider.toLowerCase().contains(kw) ||
                              providerLabel.toLowerCase().contains(kw);
                          final matchedModels = groupMatched
                              ? p.modelList
                              : p.modelList
                                  .where((m) => m.toLowerCase().contains(kw))
                                  .toList();
                          if (matchedModels.isEmpty) return const <Widget>[];
                          final customDef = settings.customProviderById(p.provider);
                          final partitioned = ModelSupport.partitionModels(
                            provider: p.provider,
                            models: matchedModels,
                            role: ModelSupportRole.image,
                            customProvider: customDef,
                            isEnglish: isEnglish,
                          );

                          return <Widget>[
                            Padding(
                              padding: const EdgeInsets.only(top: 10, bottom: 4),
                              child: Row(
                                children: [
                                  Container(
                                    width: 7,
                                    height: 7,
                                    decoration: BoxDecoration(
                                      color: AppTheme.providerColor(p.provider),
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text(
                                      '${p.name} · $providerLabel',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.labelMedium?.copyWith(
                                        fontWeight: FontWeight.w700,
                                        color: theme.colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            for (final m in partitioned.supported)
                              ListTile(
                                dense: true,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                selected: p.id == settings.activeProfileId &&
                                    p.activeModel == m,
                                leading: const Icon(Icons.auto_awesome_outlined, size: 17),
                                title: Text(m),
                                trailing: p.id == settings.activeProfileId &&
                                        p.activeModel == m
                                    ? const Icon(Icons.check_rounded, size: 18)
                                    : null,
                                onTap: () {
                                  ref.read(composerProvider.notifier).clearTempProfile();
                                  ref
                                      .read(settingsProvider.notifier)
                                      .selectProfile(p.id, model: m);
                                  Navigator.of(ctx).pop();
                                },
                              ),
                            for (final item in partitioned.unsupported)
                              ListTile(
                                dense: true,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                leading: Icon(
                                  Icons.warning_amber_rounded,
                                  size: 16,
                                  color: theme.colorScheme.onSurfaceVariant
                                      .withValues(alpha: 0.6),
                                ),
                                title: Text(
                                  item.model,
                                  style: TextStyle(
                                    color: theme.colorScheme.onSurfaceVariant
                                        .withValues(alpha: 0.65),
                                  ),
                                ),
                                subtitle: Text(
                                  item.reason,
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: theme.colorScheme.onSurfaceVariant
                                        .withValues(alpha: 0.65),
                                  ),
                                ),
                                onTap: () {
                                  AppToast.info(ctx, item.reason);
                                },
                              ),
                          ];
                        }(),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final composer = ref.watch(composerProvider);
    final settings = ref.watch(settingsProvider);
    final assetsState = ref.watch(referenceAssetsProvider);
    final batchProgress = ref.watch(tasksProvider.select((s) => s.batchProgress));
    final eligibleAutoSaveLibs = composer.referencedLibraryIds
        .map(assetsState.libraryById)
        .whereType<AssetLibrary>()
        .where((lib) => lib.autoSaveGenerated)
        .toList();
    final str = AppStrings.of(context, settings.language);
    final profile = (composer.tempProfileId != null
            ? settings.profileById(composer.tempProfileId)
            : null) ??
        settings.activeProfile;
    final activeModel = composer.tempModel ?? profile.activeModel;
    final customDef = settings.customProviderById(profile.provider);
    final caps = ModelCatalog.capabilitiesFor(
      profile,
      activeModel,
      customDef,
      composer.params,
      composer.inputImages.length,
      composer.inputImages.any((e) => e.maskPngBytes != null),
    );
    final theme = Theme.of(context);

    _promptCtrl.imageCount = composer.inputImages.length;
    if (_promptCtrl.text != composer.prompt) {
      _promptCtrl.value = TextEditingValue(
        text: composer.prompt,
        selection: TextSelection.collapsed(offset: composer.prompt.length),
      );
    }

    final matchingMentionIndices = _activeAtQuery != null
        ? [
            for (var i = 0; i < composer.inputImages.length; i++)
              if (PromptImageMentions.matchesQuery(_activeAtQuery!.query, i)) i,
          ]
        : const <int>[];

    final sizeSummary = caps.sizeMode == ImageSizeMode.aspectRatio
        ? '${composer.params.aspectRatio ?? 'auto'}${composer.params.resolution != null ? ' ${composer.params.resolution}' : ''}'
        : composer.params.size;
    final summaryParts = [
      activeModel,
      sizeSummary,
      if (composer.params.n > 1) '${composer.params.n}${str.isEnglish ? 'x' : '张'}',
      if (composer.params.quality != 'auto') composer.params.quality,
      if (caps.supportsModeration && composer.params.moderation != 'auto')
        '${str.isEnglish ? 'Mod' : '审核'}:${composer.params.moderation}',
      if (caps.supportsSafetyTolerance && composer.params.safetyTolerance != null)
        '${str.isEnglish ? 'Safe' : '安全'}:${composer.params.safetyTolerance}',
    ];

    return Container(
      decoration: BoxDecoration(
        color: theme.bottomSheetTheme.backgroundColor,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(
          top: BorderSide(
            color: theme.dividerColor.withValues(alpha: 0.85),
            width: 1,
          ),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(
              alpha: theme.brightness == Brightness.dark ? 0.38 : 0.07,
            ),
            blurRadius: 24,
            offset: const Offset(0, -6),
          ),
        ],
      ),
      child: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 980),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
              child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // 批量提交进度条 + 停止按钮
              if (batchProgress != null) ...[
                Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: theme.dividerColor),
                  ),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          value: batchProgress.total > 0
                              ? batchProgress.finished / batchProgress.total
                              : null,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          str.isEnglish
                              ? 'Batch: ${batchProgress.finished}/${batchProgress.total} done (${batchProgress.started} started)'
                              : '批量执行中：已完成 ${batchProgress.finished}/${batchProgress.total}（已提交 ${batchProgress.started}）',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall,
                        ),
                      ),
                      TextButton(
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          minimumSize: const Size(0, 28),
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: () {
                          ref.read(tasksProvider.notifier).stopBatch();
                          AppToast.info(
                            context,
                            str.isEnglish ? 'Stopped remaining batch tasks' : '已停止剩余批量任务',
                          );
                        },
                        child: Text(
                          str.isEnglish ? 'Stop' : '停止剩余',
                          style: TextStyle(
                            color: theme.colorScheme.error,
                            fontWeight: FontWeight.w600,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],

              // 临时复用 API 配置提示条
              if (composer.hasTempProfile) ...[
                Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: theme.dividerColor),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.replay_circle_filled_outlined, size: 15),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          str.isEnglish
                              ? 'Temp profile: ${composer.tempProfileName ?? ''} · $activeModel'
                              : '本次临时使用：${composer.tempProfileName ?? ''} · $activeModel',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall,
                        ),
                      ),
                      InkWell(
                        onTap: () =>
                            ref.read(composerProvider.notifier).clearTempProfile(),
                        child: const Padding(
                          padding: EdgeInsets.all(2),
                          child: Icon(Icons.close_rounded, size: 15),
                        ),
                      ),
                    ],
                  ),
                ),
              ],

              // 自动存入提示条：
              // 1. 仅 1 个开启自动存入（无论是单库还是多库中仅 1 个开启）-> 展示自动存入提示（可点击本次跳过）
              // 2. 多个开启自动存入 -> 不自动存入，提示成图后使用任务卡片蓝色按钮自选存入
              if (eligibleAutoSaveLibs.length == 1) ...[
                () {
                  final lib = eligibleAutoSaveLibs.first;
                  final enabledThisRun =
                      !composer.excludedAutoSaveLibraryIds.contains(lib.id);
                  return Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: theme.dividerColor),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          enabledThisRun
                              ? Icons.auto_mode_rounded
                              : Icons.pause_circle_outline_rounded,
                          size: 14,
                          color: enabledThisRun
                              ? const Color(0xFF3B82F6)
                              : theme.colorScheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            enabledThisRun
                                ? '成图将自动存入「${lib.name}」${(!GallerySaverService.isDesktop && lib.syncToAlbum) ? '并同步相册' : ''}'
                                : '已暂跳过自动存入「${lib.name}」',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        InkWell(
                          borderRadius: BorderRadius.circular(6),
                          onTap: () => ref
                              .read(composerProvider.notifier)
                              .toggleAutoSaveLibrary(lib.id),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 6, vertical: 2),
                            child: Text(
                              enabledThisRun ? '本次跳过' : '恢复',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: theme.colorScheme.primary,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                }(),
              ] else if (eligibleAutoSaveLibs.length >= 2) ...[
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: theme.dividerColor),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.library_add_outlined,
                        size: 14,
                        color: Color(0xFF3B82F6),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '已引用 ${eligibleAutoSaveLibs.length} 个自动存入资料库，本次不自动存入，成图后可点蓝色按钮自选',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],

              // 参考图横向条
              if (composer.inputImages.isNotEmpty) ...[
                SizedBox(
                  height: 68,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: composer.inputImages.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 8),
                    itemBuilder: (_, idx) {
                      final item = composer.inputImages[idx];
                      final displayLabel = InputImageDraft.displayLabelFor(
                        composer.inputImages,
                        idx,
                      );
                      return GestureDetector(
                        onTap: () => _handleReferenceTap(item, idx),
                        onLongPress: () => _showReferenceActions(item, idx),
                        child: Stack(
                          children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(10),
                              child: Image.memory(
                                item.bytes,
                                width: 68,
                                height: 68,
                                cacheWidth: 180,
                                filterQuality: FilterQuality.low,
                                gaplessPlayback: true,
                                fit: BoxFit.cover,
                              ),
                            ),
                            Positioned(
                              top: 3,
                              left: 3,
                              right: 20,
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 4.5, vertical: 1.5),
                                  decoration: BoxDecoration(
                                    color: Colors.black.withValues(alpha: 0.78),
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: Text(
                                    displayLabel,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 9.5,
                                      fontWeight: FontWeight.w700,
                                      height: 1.15,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            if (item.role != ReferenceImageRole.general ||
                                item.maskPngBytes != null ||
                                item.markupPngBytes != null ||
                                item.comments.isNotEmpty)
                              Positioned(
                                bottom: 3,
                                left: 3,
                                right: 3,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 4, vertical: 1),
                                  decoration: BoxDecoration(
                                    color: Colors.black.withValues(alpha: 0.82),
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: Text(
                                    [
                                      if (item.role != ReferenceImageRole.general)
                                        item.role.shortLabelZh,
                                      if (item.maskPngBytes != null)
                                        (item.inpaintCropRect != null ? '局部遮罩' : '遮罩'),
                                      if (item.markupPngBytes != null) '画板',
                                      if (item.comments.isNotEmpty)
                                        '评${item.comments.length}',
                                    ].join('/'),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                        color: Colors.white, fontSize: 9),
                                  ),
                                ),
                              ),
                            Positioned(
                              top: 2,
                              right: 2,
                              child: GestureDetector(
                                onTap: () => ref
                                    .read(composerProvider.notifier)
                                    .removeInputImage(item.id),
                                child: Container(
                                  decoration: const BoxDecoration(
                                    color: Colors.black87,
                                    shape: BoxShape.circle,
                                  ),
                                  padding: const EdgeInsets.all(2),
                                  child: const Icon(Icons.close,
                                      size: 11, color: Colors.white),
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 8),
              ],

              // 输入 `@` 时弹出的参考图快捷候选条
              if (matchingMentionIndices.isNotEmpty) ...[
                Container(
                  height: 46,
                  margin: const EdgeInsets.only(bottom: 6),
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: theme.dividerColor),
                  ),
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: matchingMentionIndices.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 6),
                    itemBuilder: (_, listIdx) {
                      final imgIdx = matchingMentionIndices[listIdx];
                      final draft = composer.inputImages[imgIdx];
                      return InkWell(
                        borderRadius: BorderRadius.circular(9),
                        onTap: () => _insertAtMention(imgIdx),
                        child: Container(
                          padding: const EdgeInsets.fromLTRB(4, 3, 10, 3),
                          decoration: BoxDecoration(
                            color: theme.cardColor,
                            borderRadius: BorderRadius.circular(9),
                            border: Border.all(color: theme.dividerColor),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              ClipRRect(
                                borderRadius: BorderRadius.circular(6),
                                child: Image.memory(
                                  draft.bytes,
                                  width: 28,
                                  height: 28,
                                  cacheWidth: 80,
                                  filterQuality: FilterQuality.low,
                                  gaplessPlayback: true,
                                  fit: BoxFit.cover,
                                ),
                              ),
                              const SizedBox(width: 6),
                              () {
                                final mention = PromptImageMentions.labelFor(imgIdx);
                                final smartName = InputImageDraft.displayLabelFor(
                                  composer.inputImages,
                                  imgIdx,
                                );
                                final extra = smartName != '图${imgIdx + 1}'
                                    ? smartName
                                    : (draft.role != ReferenceImageRole.general
                                        ? draft.role.shortLabelZh
                                        : '');
                                return Text(
                                  extra.isNotEmpty ? '$mention · $extra' : mention,
                                  style: const TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                );
                              }(),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],

              // 提示词自动补全候选列表（参考 a1111-sd-webui-tagcomplete：分类着色、别名跳转、中文翻译、热度与常用排序）
              if (matchingMentionIndices.isEmpty && _tagSuggestions.isNotEmpty) ...[
                Container(
                  constraints: const BoxConstraints(maxHeight: 168),
                  margin: const EdgeInsets.only(bottom: 6),
                  decoration: BoxDecoration(
                    color: theme.cardColor,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: theme.dividerColor),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(10, 4, 4, 2),
                        child: Row(
                          children: [
                            Text(
                              _activeTagQuery?.isChantTrigger == true
                                  ? '咒语补全 (${_tagSuggestions.length})'
                                  : 'Tag 补全 (${_tagSuggestions.length}) · 输入 * 可模糊匹配',
                              style: theme.textTheme.labelSmall?.copyWith(
                                fontSize: 10.5,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                            const Spacer(),
                            InkWell(
                              borderRadius: BorderRadius.circular(10),
                              onTap: () => setState(() {
                                _activeTagQuery = null;
                                _tagSuggestions = const [];
                              }),
                              child: const Padding(
                                padding: EdgeInsets.all(4),
                                child: Icon(Icons.close_rounded, size: 14),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Divider(height: 1),
                      Flexible(
                        child: ListView.separated(
                          shrinkWrap: true,
                          padding: EdgeInsets.zero,
                          itemCount: _tagSuggestions.length,
                          separatorBuilder: (_, _) => const Divider(height: 1),
                          itemBuilder: (_, idx) {
                            final item = _tagSuggestions[idx];
                            final tagColor = TagAutocompleteEngine.colorForCategory(
                              item.entry.category,
                              theme.brightness,
                            );
                            final mainLabel = item.matchedAlias != null
                                ? '${item.matchedAlias} ➝ ${item.entry.name}'
                                : item.entry.name;
                            final metaText = item.entry.count > 0
                                ? TagAutocompleteEngine.formatCount(item.entry.count)
                                : (item.entry.meta ?? '');

                            return InkWell(
                              onTap: () => _applyTagSuggestion(item),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 7,
                                ),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: RichText(
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        text: TextSpan(
                                          children: [
                                            TextSpan(
                                              text: mainLabel,
                                              style: TextStyle(
                                                color: tagColor,
                                                fontSize: 12.5,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                            if (item.translation != null &&
                                                item.translation!.isNotEmpty)
                                              TextSpan(
                                                text: '  [${item.translation}]',
                                                style: TextStyle(
                                                  color: theme
                                                      .colorScheme.onSurfaceVariant,
                                                  fontSize: 11.5,
                                                ),
                                              ),
                                          ],
                                        ),
                                      ),
                                    ),
                                    if (item.isFrequent)
                                      const Padding(
                                        padding: EdgeInsets.only(left: 4),
                                        child: Text('✨',
                                            style: TextStyle(fontSize: 11)),
                                      ),
                                    if (item.alreadyInPrompt)
                                      const Padding(
                                        padding: EdgeInsets.only(left: 4),
                                        child: Text('🔁',
                                            style: TextStyle(fontSize: 11)),
                                      ),
                                    if (metaText.isNotEmpty)
                                      Padding(
                                        padding: const EdgeInsets.only(left: 8),
                                        child: Text(
                                          metaText,
                                          style: TextStyle(
                                            color:
                                                theme.colorScheme.onSurfaceVariant,
                                            fontSize: 11,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ],

              // 提示词输入区（桌面端支持 Ctrl+Enter 发送、Ctrl+Shift+V 粘贴剪贴板图片、Esc 关闭补全浮层）
              CallbackShortcuts(
                bindings: <ShortcutActivator, VoidCallback>{
                  const SingleActivator(LogicalKeyboardKey.enter, control: true):
                      () {
                    if (!_submitting) _submit();
                  },
                  if (ImageClipboardService.supportsPasteImage)
                    const SingleActivator(
                      LogicalKeyboardKey.keyV,
                      control: true,
                      shift: true,
                    ): _pasteImageFromClipboard,
                  const SingleActivator(LogicalKeyboardKey.escape): () {
                    if (_activeAtQuery != null || _tagSuggestions.isNotEmpty) {
                      setState(() {
                        _activeAtQuery = null;
                        _activeTagQuery = null;
                        _tagSuggestions = const [];
                      });
                    }
                  },
                },
                child: TextField(
                  controller: _promptCtrl,
                  focusNode: _promptFocus,
                  minLines: 1,
                  maxLines: 5,
                  onChanged: (v) {
                    ref.read(composerProvider.notifier).setPrompt(v);
                    _onPromptCursorOrTextChanged();
                  },
                  decoration: InputDecoration(
                    hintText: settings.batchPromptEnabled
                        ? '批量模式：输入多条提示词，空两行分隔…'
                        : composer.inputImages.isNotEmpty
                            ? (GallerySaverService.isDesktop
                                ? '描述修改需求，输入 @ 指定参考图（Ctrl+Enter 发送）…'
                                : '描述修改需求，输入 @ 可指定参考图（如 @图1）…')
                            : (GallerySaverService.isDesktop
                                ? '描述你想生成的画面（Ctrl+Enter 发送）…'
                                : '描述你想生成的画面…'),
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(height: 8),

              // 底部单行工具栏：+参考图 / 统一参数设置下拉按钮 / 纯色生成主按钮
              Row(
                children: [
                  PopupMenuButton<String>(
                    tooltip: str.isEnglish
                        ? 'Add reference image, URL, sketch or history'
                        : '添加参考图、链接、草图或历史提示词',
                    onSelected: (val) {
                      if (val == 'assets') ReferenceAssetsSheet.show(context);
                      if (val == 'paste') _pasteImageFromClipboard();
                      if (val == 'gallery') _pickImages(ImageSource.gallery);
                      if (val == 'camera') _pickImages(ImageSource.camera);
                      if (val == 'url') _openAddImageUrlsDialog();
                      if (val == 'sketch') _openBlankSketch();
                      if (val == 'history') _openPromptHistorySheet();
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        value: 'assets',
                        child: ListTile(
                          dense: true,
                          leading: const Icon(Icons.collections_bookmark_outlined),
                          title: Text(str.isEnglish
                              ? 'Character & Style Assets'
                              : '角色与风格资产库'),
                        ),
                      ),
                      if (ImageClipboardService.supportsPasteImage)
                        PopupMenuItem(
                          value: 'paste',
                          child: ListTile(
                            dense: true,
                            leading: const Icon(Icons.content_paste_rounded),
                            title: Text(str.isEnglish
                                ? 'Paste Image from Clipboard'
                                : '从剪贴板粘贴图片 (Ctrl+Shift+V)'),
                          ),
                        ),
                      PopupMenuItem(
                        value: 'gallery',
                        child: ListTile(
                          dense: true,
                          leading: const Icon(Icons.photo_library_outlined),
                          title: Text(str.isEnglish
                              ? 'Pick Image Files'
                              : (GallerySaverService.isDesktop
                                  ? '从本地选择参考图'
                                  : '从相册选择参考图')),
                        ),
                      ),
                      PopupMenuItem(
                        value: 'url',
                        child: ListTile(
                          dense: true,
                          leading: const Icon(Icons.link_rounded),
                          title: Text(str.isEnglish ? 'Add from Image URLs' : '通过链接添加参考图'),
                        ),
                      ),
                      if (!GallerySaverService.isDesktop)
                        PopupMenuItem(
                          value: 'camera',
                          child: ListTile(
                            dense: true,
                            leading: const Icon(Icons.camera_alt_outlined),
                            title: Text(str.isEnglish ? 'Take Photo' : '拍照作为参考图'),
                          ),
                        ),
                      PopupMenuItem(
                        value: 'sketch',
                        child: ListTile(
                          dense: true,
                          leading: const Icon(Icons.draw_outlined),
                          title: Text(str.isEnglish ? 'Blank Sketch Board' : '打开空白画板'),
                        ),
                      ),
                      PopupMenuItem(
                        value: 'history',
                        child: ListTile(
                          dense: true,
                          leading: const Icon(Icons.history_rounded),
                          title: Text(str.isEnglish ? 'Prompt History' : '历史提示词'),
                        ),
                      ),
                    ],
                    child: Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        color: theme.colorScheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: theme.dividerColor.withValues(alpha: 0.85),
                        ),
                      ),
                      child: const Icon(Icons.add_rounded, size: 21),
                    ),
                  ),
                  const SizedBox(width: 6),

                  // 快捷入口：角色与风格资产库（图标绝对居中，角标贴合右上角外缘，绝不挤压图标）
                  InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () => ReferenceAssetsSheet.show(context),
                    child: Tooltip(
                      message: str.isEnglish ? 'Asset Libraries' : '角色与风格资料库',
                      child: SizedBox(
                        width: 42,
                        height: 42,
                        child: Stack(
                          clipBehavior: Clip.none,
                          alignment: Alignment.center,
                          children: [
                            Container(
                              width: 42,
                              height: 42,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: theme.colorScheme.surfaceContainerHighest,
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(
                                  color: theme.dividerColor.withValues(alpha: 0.85),
                                ),
                              ),
                              child: const Icon(
                                Icons.collections_bookmark_outlined,
                                size: 19,
                              ),
                            ),
                            if (assetsState.libraries.isNotEmpty)
                              Positioned(
                                top: -5,
                                right: -5,
                                child: Container(
                                  constraints: const BoxConstraints(
                                    minWidth: 16,
                                    minHeight: 16,
                                  ),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 4,
                                    vertical: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF3B82F6),
                                    borderRadius: BorderRadius.circular(9),
                                    border: Border.all(
                                      color: theme.bottomSheetTheme.backgroundColor ??
                                          theme.scaffoldBackgroundColor,
                                      width: 1.5,
                                    ),
                                  ),
                                  alignment: Alignment.center,
                                  child: Text(
                                    assetsState.libraries.length > 99
                                        ? '99+'
                                        : '${assetsState.libraries.length}',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 9,
                                      fontWeight: FontWeight.w700,
                                      height: 1.0,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),

                  // 统一参数设置下拉按钮（展示当前模型与关键参数摘要，点击展开全部参数菜单）
                  Expanded(
                    child: InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: _openGenerationSettingsMenu,
                      child: Container(
                        height: 42,
                        padding: const EdgeInsets.symmetric(horizontal: 11),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: theme.dividerColor.withValues(alpha: 0.85),
                          ),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.tune_rounded, size: 16),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                summaryParts.join(' · '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.labelMedium?.copyWith(
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                            const Icon(Icons.keyboard_arrow_down_rounded, size: 16),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),

                  // 纯色高对比度主操作按钮
                  SizedBox(
                    height: 42,
                    child: FilledButton.icon(
                      onPressed: _submitting ? null : _submit,
                      style: FilledButton.styleFrom(
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                        padding: const EdgeInsets.symmetric(horizontal: 17),
                        elevation: 0,
                      ),
                      icon: _submitting
                          ? SizedBox(
                              width: 15,
                              height: 15,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: theme.colorScheme.onPrimary,
                              ),
                            )
                          : const Icon(Icons.arrow_upward_rounded, size: 18),
                      label: Text(
                        composer.inputImages.isNotEmpty
                            ? (str.isEnglish ? 'Edit' : '编辑')
                            : str.generate,
                        maxLines: 1,
                        softWrap: false,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SettingLabel extends StatelessWidget {
  final String text;

  const _SettingLabel(this.text);

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: Theme.of(context).textTheme.labelMedium?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            fontWeight: FontWeight.w700,
          ),
    );
  }
}

class _MenuDropdown extends StatelessWidget {
  final String prefix;
  final String value;
  final List<String> items;
  final String Function(String)? labelBuilder;
  final ValueChanged<String> onChanged;

  const _MenuDropdown({
    required this.prefix,
    required this.value,
    required this.items,
    this.labelBuilder,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      height: 38,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: theme.dividerColor),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: value,
          isExpanded: true,
          isDense: true,
          iconSize: 16,
          items: [
            for (final item in items)
              DropdownMenuItem(
                value: item,
                child: Text(
                  '$prefix  ${labelBuilder != null ? labelBuilder!(item) : item}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelMedium,
                ),
              ),
          ],
          onChanged: (v) {
            if (v != null) onChanged(v);
          },
        ),
      ),
    );
  }
}
