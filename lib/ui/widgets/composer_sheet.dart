import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:uuid/uuid.dart';

import '../../domain/image_utils.dart';
import '../../domain/model_catalog.dart';
import '../../domain/size_utils.dart';
import '../../models/task_models.dart';
import '../../state/services_provider.dart';
import '../../state/tasks_controller.dart';
import '../screens/mask_editor_screen.dart';
import '../screens/settings_screen.dart';
import '../screens/sketch_board_screen.dart';
import '../theme/app_theme.dart';

/// 现代化毛玻璃底部悬浮绘图面板（平滑展开/收起、服务商色标模型选择器、渐变主按钮）
class ComposerSheet extends ConsumerStatefulWidget {
  const ComposerSheet({super.key});

  @override
  ConsumerState<ComposerSheet> createState() => _ComposerSheetState();
}

class _ComposerSheetState extends ConsumerState<ComposerSheet> {
  static const _uuid = Uuid();
  final TextEditingController _promptCtrl = TextEditingController();
  final ImagePicker _picker = ImagePicker();
  bool _showMore = false;
  bool _submitting = false;

  @override
  void dispose() {
    _promptCtrl.dispose();
    super.dispose();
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
      ref.read(composerProvider.notifier).setExpanded(true);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('选择图片失败：$e')),
        );
      }
    }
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
      ref.read(composerProvider.notifier).setExpanded(true);
    }
  }

  Future<void> _showReferenceActions(InputImageDraft draft) async {
    await showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.auto_fix_high_rounded),
              title: Text(draft.maskPngBytes != null ? '重新编辑局部遮罩' : '绘制局部遮罩 (Mask)'),
              subtitle: const Text('涂抹需要 AI 局部重绘的区域'),
              onTap: () async {
                Navigator.of(ctx).pop();
                final mask = await Navigator.of(context).push<dynamic>(
                  MaterialPageRoute(
                    builder: (_) => MaskEditorScreen(baseImageBytes: draft.bytes),
                  ),
                );
                if (mask != null) {
                  ref.read(composerProvider.notifier).updateInputImage(
                        draft.copyWith(maskPngBytes: mask),
                      );
                }
              },
            ),
            ListTile(
              leading: const Icon(Icons.draw_rounded),
              title: Text(draft.markupPngBytes != null ? '重新画板标注' : '画板标注 (Sketch)'),
              subtitle: const Text('在参考图上涂鸦或圈选修改说明'),
              onTap: () async {
                Navigator.of(ctx).pop();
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
              },
            ),
            if (draft.maskPngBytes != null || draft.markupPngBytes != null)
              ListTile(
                leading: const Icon(Icons.layers_clear_rounded),
                title: const Text('清除遮罩与标注'),
                onTap: () {
                  Navigator.of(ctx).pop();
                  ref.read(composerProvider.notifier).updateInputImage(
                        draft.copyWith(clearMask: true, clearMarkup: true),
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
    );
  }

  Future<void> _submit() async {
    if (_submitting) return;
    final settings = ref.read(settingsProvider);
    final profile = settings.activeProfile;
    if (profile.apiKey.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('请先在设置中填写 API Key（支持一键导入 APIMart / 摸鱼AI 等预置）'),
          action: SnackBarAction(
            label: '去设置',
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const SettingsScreen()),
            ),
          ),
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
      ref.read(composerProvider.notifier).setExpanded(false);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('$e')),
        );
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _pickModelSheet() async {
    final settings = ref.read(settingsProvider);
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.62,
          maxChildSize: 0.9,
          builder: (_, sc) => ListView(
            controller: sc,
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 20),
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 12),
                  decoration: BoxDecoration(
                    color: Theme.of(context)
                        .colorScheme
                        .onSurfaceVariant
                        .withValues(alpha: 0.35),
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
              Row(
                children: [
                  Text(
                    '选择模型与服务商',
                    style: Theme.of(context)
                        .textTheme
                        .titleMedium
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  const Spacer(),
                  TextButton.icon(
                    onPressed: () {
                      Navigator.of(ctx).pop();
                      Navigator.of(context).push(
                        MaterialPageRoute(builder: (_) => const SettingsScreen()),
                      );
                    },
                    icon: const Icon(Icons.tune_rounded, size: 16),
                    label: const Text('管理 / 预置'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              for (final p in settings.profiles.where((e) => e.showInModelList)) ...[
                Padding(
                  padding: const EdgeInsets.only(top: 10, bottom: 4),
                  child: Row(
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: AppTheme.providerColor(p.provider),
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '${p.name} · ${p.provider}',
                        style: Theme.of(context).textTheme.labelMedium?.copyWith(
                              color: AppTheme.providerColor(p.provider),
                              fontWeight: FontWeight.w700,
                            ),
                      ),
                    ],
                  ),
                ),
                for (final m in p.modelList)
                  ListTile(
                    dense: true,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    selected: p.id == settings.activeProfileId && p.activeModel == m,
                    selectedTileColor: AppTheme.brandIndigo.withValues(alpha: 0.14),
                    leading: const Icon(Icons.auto_awesome_rounded, size: 18),
                    title: Text(m, style: const TextStyle(fontWeight: FontWeight.w500)),
                    trailing: p.id == settings.activeProfileId && p.activeModel == m
                        ? const Icon(Icons.check_circle_rounded,
                            size: 18, color: AppTheme.brandIndigo)
                        : null,
                    onTap: () {
                      ref.read(settingsProvider.notifier).selectProfile(p.id, model: m);
                      Navigator.of(ctx).pop();
                    },
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _pickSizeSheet(ModelCapabilities caps) async {
    final composer = ref.read(composerProvider);
    final params = composer.params;

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) {
          final currentParams = ref.read(composerProvider).params;
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 22),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    caps.sizeMode == ImageSizeMode.aspectRatio ? '比例与分辨率档位' : '图像尺寸设置',
                    style: Theme.of(context)
                        .textTheme
                        .titleMedium
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 12),
                  if (caps.sizeMode == ImageSizeMode.aspectRatio) ...[
                    const Text('画面比例', style: TextStyle(fontSize: 12)),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final r in caps.aspectRatios)
                          ChoiceChip(
                            label: Text(r),
                            selected: (currentParams.aspectRatio ?? 'auto') == r,
                            onSelected: (_) {
                              ref.read(composerProvider.notifier).updateParams(
                                    currentParams.copyWith(aspectRatio: r),
                                  );
                              setModalState(() {});
                            },
                          ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    const Text('分辨率档位', style: TextStyle(fontSize: 12)),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        ChoiceChip(
                          label: const Text('默认'),
                          selected: currentParams.resolution == null,
                          onSelected: (_) {
                            ref.read(composerProvider.notifier).updateParams(
                                  currentParams.copyWith(clearResolution: true),
                                );
                            setModalState(() {});
                          },
                        ),
                        for (final res in caps.resolutions)
                          ChoiceChip(
                            label: Text(res),
                            selected: currentParams.resolution == res,
                            onSelected: (_) {
                              ref.read(composerProvider.notifier).updateParams(
                                    currentParams.copyWith(resolution: res),
                                  );
                              setModalState(() {});
                            },
                          ),
                      ],
                    ),
                  ] else ...[
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final preset in [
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
                            selected: currentParams.size == preset,
                            onSelected: (_) {
                              ref.read(composerProvider.notifier).updateParams(
                                    currentParams.copyWith(size: preset),
                                  );
                              setModalState(() {});
                            },
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    const Text('按档位 + 比例快速计算：', style: TextStyle(fontSize: 12)),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final tier in caps.resolutions)
                          for (final ratio in const ['1:1', '2:3', '3:2', '16:9', '9:16'])
                            ActionChip(
                              label: Text('$tier $ratio'),
                              onPressed: () {
                                final px = SizeUtils.calculateSizeFromTierAndRatio(
                                  tier,
                                  ratio,
                                  seedream: caps.sizeMode == ImageSizeMode.seedream,
                                );
                                if (px != null) {
                                  ref.read(composerProvider.notifier).updateParams(
                                        params.copyWith(size: px),
                                      );
                                  Navigator.of(ctx).pop();
                                }
                              },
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
    );
  }

  @override
  Widget build(BuildContext context) {
    final composer = ref.watch(composerProvider);
    final settings = ref.watch(settingsProvider);
    final profile = settings.activeProfile;
    final customDef = settings.customProviderById(profile.provider);
    final caps = ModelCatalog.capabilitiesFor(profile, profile.activeModel, customDef);
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    if (_promptCtrl.text != composer.prompt) {
      _promptCtrl.value = TextEditingValue(
        text: composer.prompt,
        selection: TextSelection.collapsed(offset: composer.prompt.length),
      );
    }

    final sizeDisplay = caps.sizeMode == ImageSizeMode.aspectRatio
        ? '${composer.params.aspectRatio ?? 'auto'}${composer.params.resolution != null ? ' · ${composer.params.resolution}' : ''}'
        : composer.params.size;

    return ClipRRect(
      borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
        child: Container(
          decoration: BoxDecoration(
            color: (theme.bottomSheetTheme.backgroundColor ?? theme.cardColor)
                .withValues(alpha: isDark ? 0.90 : 0.95),
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
            border: Border(
              top: BorderSide(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.10)
                    : theme.dividerColor,
                width: 1,
              ),
            ),
          ),
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 6, 14, 12),
              child: AnimatedSize(
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeOutCubic,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // 顶部展开手柄
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => ref
                          .read(composerProvider.notifier)
                          .setExpanded(!composer.expanded),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Center(
                          child: Container(
                            width: 40,
                            height: 4,
                            decoration: BoxDecoration(
                              color: theme.colorScheme.onSurfaceVariant
                                  .withValues(alpha: 0.35),
                              borderRadius: BorderRadius.circular(4),
                            ),
                          ),
                        ),
                      ),
                    ),

                    // 参考图横向预览条
                    if (composer.inputImages.isNotEmpty) ...[
                      SizedBox(
                        height: 66,
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          itemCount: composer.inputImages.length,
                          separatorBuilder: (_, _) => const SizedBox(width: 8),
                          itemBuilder: (_, idx) {
                            final item = composer.inputImages[idx];
                            return GestureDetector(
                              onTap: () => _showReferenceActions(item),
                              child: Stack(
                                children: [
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(12),
                                    child: Image.memory(
                                      item.bytes,
                                      width: 66,
                                      height: 66,
                                      fit: BoxFit.cover,
                                    ),
                                  ),
                                  if (item.maskPngBytes != null ||
                                      item.markupPngBytes != null)
                                    Positioned(
                                      bottom: 4,
                                      left: 4,
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 5, vertical: 1.5),
                                        decoration: BoxDecoration(
                                          gradient: AppTheme.buttonGradient,
                                          borderRadius: BorderRadius.circular(5),
                                        ),
                                        child: Text(
                                          item.maskPngBytes != null ? '遮罩' : '标注',
                                          style: const TextStyle(
                                              color: Colors.white, fontSize: 9.5),
                                        ),
                                      ),
                                    ),
                                  Positioned(
                                    top: 3,
                                    right: 3,
                                    child: GestureDetector(
                                      onTap: () => ref
                                          .read(composerProvider.notifier)
                                          .removeInputImage(item.id),
                                      child: Container(
                                        decoration: const BoxDecoration(
                                          color: Colors.black87,
                                          shape: BoxShape.circle,
                                        ),
                                        padding: const EdgeInsets.all(2.5),
                                        child: const Icon(Icons.close,
                                            size: 12, color: Colors.white),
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

                    // 提示词输入框
                    TextField(
                      controller: _promptCtrl,
                      minLines: composer.expanded ? 2 : 1,
                      maxLines: 5,
                      onTap: () {
                        if (!composer.expanded) {
                          ref.read(composerProvider.notifier).setExpanded(true);
                        }
                      },
                      onChanged: (v) => ref.read(composerProvider.notifier).setPrompt(v),
                      decoration: InputDecoration(
                        hintText: settings.batchPromptEnabled
                            ? '批量模式：输入多条提示词，空两行分隔…'
                            : '描述你想生成的画面，或点 + 添加参考图…',
                        isDense: true,
                      ),
                    ),

                    if (composer.expanded) ...[
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            flex: 6,
                            child: _PillButton(
                              dotColor: AppTheme.providerColor(profile.provider),
                              label: profile.activeModel,
                              trailing: Icons.keyboard_arrow_down_rounded,
                              onTap: _pickModelSheet,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            flex: 4,
                            child: _PillButton(
                              prefix: '尺寸',
                              label: sizeDisplay,
                              onTap: () => _pickSizeSheet(caps),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          if (caps.supportsQuality) ...[
                            Expanded(
                              child: _PillDropdown(
                                prefix: '质量',
                                value: caps.qualityOptions.contains(composer.params.quality)
                                    ? composer.params.quality
                                    : 'auto',
                                items: caps.qualityOptions,
                                onChanged: (v) =>
                                    ref.read(composerProvider.notifier).updateParams(
                                          composer.params.copyWith(quality: v),
                                        ),
                              ),
                            ),
                            const SizedBox(width: 8),
                          ],
                          Expanded(
                            child: _PillDropdown(
                              prefix: '数量',
                              value: '${composer.params.n}',
                              items: const ['1', '2', '3', '4'],
                              onChanged: (v) =>
                                  ref.read(composerProvider.notifier).updateParams(
                                        composer.params.copyWith(n: int.tryParse(v) ?? 1),
                                      ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),

                      InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () => setState(() => _showMore = !_showMore),
                        child: Container(
                          width: double.infinity,
                          padding:
                              const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.surfaceContainerHighest
                                .withValues(alpha: 0.45),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  '更多 · ${composer.params.outputFormat.toUpperCase()} · 背景 ${composer.params.background}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall,
                                ),
                              ),
                              Icon(
                                _showMore
                                    ? Icons.keyboard_arrow_up_rounded
                                    : Icons.keyboard_arrow_down_rounded,
                                size: 18,
                              ),
                            ],
                          ),
                        ),
                      ),

                      if (_showMore) ...[
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            if (caps.supportsOutputFormat)
                              SizedBox(
                                width: 130,
                                child: _PillDropdown(
                                  prefix: '格式',
                                  value: caps.outputFormats
                                          .contains(composer.params.outputFormat)
                                      ? composer.params.outputFormat
                                      : caps.outputFormats.first,
                                  items: caps.outputFormats,
                                  onChanged: (v) =>
                                      ref.read(composerProvider.notifier).updateParams(
                                            composer.params.copyWith(outputFormat: v),
                                          ),
                                ),
                              ),
                            if (caps.supportsBackground)
                              SizedBox(
                                width: 150,
                                child: _PillDropdown(
                                  prefix: '背景',
                                  value: composer.params.background,
                                  items: const ['auto', 'transparent', 'opaque'],
                                  onChanged: (v) =>
                                      ref.read(composerProvider.notifier).updateParams(
                                            composer.params.copyWith(background: v),
                                          ),
                                ),
                              ),
                            if (caps.supportsComplexity)
                              SizedBox(
                                width: 145,
                                child: _PillDropdown(
                                  prefix: '复杂度',
                                  value: composer.params.complexity,
                                  items: const ['auto', 'low', 'medium', 'high'],
                                  onChanged: (v) =>
                                      ref.read(composerProvider.notifier).updateParams(
                                            composer.params.copyWith(complexity: v),
                                          ),
                                ),
                              ),
                            if (caps.supportsThinkingLevel)
                              SizedBox(
                                width: 150,
                                child: _PillDropdown(
                                  prefix: '思考',
                                  value: composer.params.thinkingLevel ?? 'auto',
                                  items: const ['auto', 'minimal', 'low', 'medium', 'high'],
                                  onChanged: (v) =>
                                      ref.read(composerProvider.notifier).updateParams(
                                            composer.params.copyWith(thinkingLevel: v),
                                          ),
                                ),
                              ),
                            if (caps.supportsGoogleSearch)
                              FilterChip(
                                label: const Text('联网搜索'),
                                selected: composer.params.googleSearch,
                                onSelected: (v) =>
                                    ref.read(composerProvider.notifier).updateParams(
                                          composer.params.copyWith(googleSearch: v),
                                        ),
                              ),
                            if (caps.supportsImageSearch)
                              FilterChip(
                                label: const Text('图片搜索'),
                                selected: composer.params.imageSearch,
                                onSelected: (v) =>
                                    ref.read(composerProvider.notifier).updateParams(
                                          composer.params.copyWith(imageSearch: v),
                                        ),
                              ),
                            if (caps.supportsWatermark)
                              FilterChip(
                                label: const Text('去水印'),
                                selected: !(composer.params.watermark ?? false),
                                onSelected: (v) =>
                                    ref.read(composerProvider.notifier).updateParams(
                                          composer.params.copyWith(watermark: !v),
                                        ),
                              ),
                          ],
                        ),
                      ],
                    ],

                    const SizedBox(height: 10),
                    // 底部主操作栏
                    Row(
                      children: [
                        PopupMenuButton<String>(
                          tooltip: '添加参考图或草图',
                          onSelected: (val) {
                            if (val == 'gallery') _pickImages(ImageSource.gallery);
                            if (val == 'camera') _pickImages(ImageSource.camera);
                            if (val == 'sketch') _openBlankSketch();
                          },
                          itemBuilder: (_) => const [
                            PopupMenuItem(
                              value: 'gallery',
                              child: ListTile(
                                dense: true,
                                leading: Icon(Icons.photo_library_outlined),
                                title: Text('从相册选择参考图'),
                              ),
                            ),
                            PopupMenuItem(
                              value: 'camera',
                              child: ListTile(
                                dense: true,
                                leading: Icon(Icons.camera_alt_outlined),
                                title: Text('拍照作为参考图'),
                              ),
                            ),
                            PopupMenuItem(
                              value: 'sketch',
                              child: ListTile(
                                dense: true,
                                leading: Icon(Icons.draw_outlined),
                                title: Text('打开空白画板'),
                              ),
                            ),
                          ],
                          child: Container(
                            width: 46,
                            height: 46,
                            decoration: BoxDecoration(
                              color: theme.colorScheme.surfaceContainerHighest
                                  .withValues(alpha: 0.72),
                              borderRadius: BorderRadius.circular(15),
                              border: Border.all(color: theme.dividerColor),
                            ),
                            child: const Icon(Icons.add_rounded),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Container(
                            height: 46,
                            decoration: BoxDecoration(
                              gradient: _submitting ? null : AppTheme.buttonGradient,
                              color: _submitting
                                  ? theme.colorScheme.surfaceContainerHighest
                                  : null,
                              borderRadius: BorderRadius.circular(15),
                              boxShadow: _submitting
                                  ? null
                                  : [
                                      BoxShadow(
                                        color: AppTheme.brandIndigo.withValues(alpha: 0.35),
                                        blurRadius: 14,
                                        offset: const Offset(0, 4),
                                      ),
                                    ],
                            ),
                            child: Material(
                              color: Colors.transparent,
                              child: InkWell(
                                borderRadius: BorderRadius.circular(15),
                                onTap: _submitting ? null : _submit,
                                child: Center(
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      if (_submitting)
                                        const SizedBox(
                                          width: 16,
                                          height: 16,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: Colors.white,
                                          ),
                                        )
                                      else
                                        const Icon(Icons.auto_awesome_rounded,
                                            size: 18, color: Colors.white),
                                      const SizedBox(width: 8),
                                      Text(
                                        composer.inputImages.isNotEmpty
                                            ? '编辑图像'
                                            : '生成图像',
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontWeight: FontWeight.w700,
                                          fontSize: 15,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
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
      ),
    );
  }
}

class _PillButton extends StatelessWidget {
  final String? prefix;
  final Color? dotColor;
  final String label;
  final IconData? trailing;
  final VoidCallback onTap;

  const _PillButton({
    this.prefix,
    this.dotColor,
    required this.label,
    this.trailing,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: onTap,
      child: Container(
        height: 38,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.65),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: theme.dividerColor.withValues(alpha: 0.8)),
        ),
        child: Row(
          children: [
            if (dotColor != null) ...[
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
              ),
              const SizedBox(width: 7),
            ],
            if (prefix != null) ...[
              Text(
                prefix!,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: 6),
            ],
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w600),
              ),
            ),
            if (trailing != null) Icon(trailing, size: 16),
          ],
        ),
      ),
    );
  }
}

class _PillDropdown extends StatelessWidget {
  final String prefix;
  final String value;
  final List<String> items;
  final ValueChanged<String> onChanged;

  const _PillDropdown({
    required this.prefix,
    required this.value,
    required this.items,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      height: 38,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: theme.dividerColor.withValues(alpha: 0.8)),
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
                  '$prefix  $item',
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
