import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../../domain/image_utils.dart';
import '../../models/reference_asset.dart';
import '../../models/task_models.dart';
import '../../services/gallery_album_service.dart';
import '../../services/gallery_saver_service.dart';
import '../../state/reference_assets_controller.dart';
import '../../state/services_provider.dart';
import '../../storage/image_store.dart';
import '../widgets/app_toast.dart';
import '../widgets/confirm_dialog.dart';
import '../widgets/stored_image_view.dart';
import 'lightbox_screen.dart';

/// 角色与风格资产库（支持整册相册导入、分享多相册自动分库、库内挑选参考资产子集、单库“自动存入生成图”开关）
class ReferenceAssetsSheet extends ConsumerStatefulWidget {
  const ReferenceAssetsSheet({super.key});

  static Future<void> show(BuildContext context) {
    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: const BoxConstraints(maxWidth: 960),
      builder: (_) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.88,
        minChildSize: 0.52,
        maxChildSize: 0.96,
        builder: (_, sc) => _ReferenceAssetsSheetBody(scrollController: sc),
      ),
    );
  }

  /// 点击任务卡片蓝色按钮弹出：快速将任务成图保存到一个或多个资料库（本次引用库置顶，支持搜索与同步手机相册）
  static Future<void> showSaveTaskToLibrariesSheet(
    BuildContext context,
    WidgetRef ref,
    TaskRecord task,
  ) async {
    if (task.outputImageIds.isEmpty) return;
    if (!ref.read(referenceAssetsProvider).loaded) {
      await ref.read(referenceAssetsProvider.notifier).load();
    }
    if (!context.mounted) return;

    final selectedLibIds = <String>{};
    final selectedImageIds = Set<String>.from(task.outputImageIds);
    var search = '';

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: const BoxConstraints(maxWidth: 680),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => Consumer(
          builder: (ctx, modalRef, _) {
            final theme = Theme.of(ctx);
            final assetsState = modalRef.watch(referenceAssetsProvider);
            final alreadyInLibIds = assetsState
                .libraryIdsContainingAnyImage(selectedImageIds);
            final refLibSet = task.referencedLibraryIds.toSet();

            final sortedLibs = [...assetsState.libraries]..sort((a, b) {
                final aRef = refLibSet.contains(a.id) ? 0 : 1;
                final bRef = refLibSet.contains(b.id) ? 0 : 1;
                if (aRef != bRef) return aRef.compareTo(bRef);
                return b.updatedAt.compareTo(a.updatedAt);
              });

            final filteredLibs = search.trim().isEmpty
                ? sortedLibs
                : sortedLibs
                    .where((l) => l.name
                        .toLowerCase()
                        .contains(search.trim().toLowerCase()))
                    .toList();

            return DraggableScrollableSheet(
              expand: false,
              initialChildSize: 0.78,
              minChildSize: 0.45,
              maxChildSize: 0.94,
              builder: (_, sc) => Column(
                children: [
                  Center(
                    child: Container(
                      width: 38,
                      height: 4,
                      margin: const EdgeInsets.only(top: 10, bottom: 8),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.onSurfaceVariant
                            .withValues(alpha: 0.35),
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 12, 8),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.library_add_outlined,
                          size: 20,
                          color: Color(0xFF3B82F6),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '保存到资料库',
                                style: theme.textTheme.titleMedium
                                    ?.copyWith(fontWeight: FontWeight.w700),
                              ),
                              Text(
                                '可多选一个或多个目标资料库（已将本次引用库置顶）',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                        TextButton.icon(
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                          ),
                          onPressed: () async {
                            final nameCtrl = TextEditingController();
                            final createdName = await showDialog<String>(
                              context: ctx,
                              builder: (dCtx) => AlertDialog(
                                title: const Text('新建资料库'),
                                content: Padding(
                                  padding: const EdgeInsets.only(top: 8),
                                  child: TextField(
                                    controller: nameCtrl,
                                    autofocus: true,
                                    decoration: const InputDecoration(
                                      labelText: '资料库名称',
                                      hintText: '如：主角A / 赛博画风',
                                    ),
                                  ),
                                ),
                                actions: [
                                  TextButton(
                                    onPressed: () =>
                                        Navigator.of(dCtx).pop(null),
                                    child: const Text('取消'),
                                  ),
                                  FilledButton(
                                    onPressed: () => Navigator.of(dCtx)
                                        .pop(nameCtrl.text.trim()),
                                    child: const Text('创建'),
                                  ),
                                ],
                              ),
                            );
                            nameCtrl.dispose();
                            if (createdName != null && createdName.isNotEmpty) {
                              final created = await modalRef
                                  .read(referenceAssetsProvider.notifier)
                                  .createLibrary(name: createdName);
                              setModalState(() => selectedLibIds.add(created.id));
                            }
                          },
                          icon: const Icon(Icons.add_rounded, size: 16),
                          label: const Text('新建库',
                              maxLines: 1, softWrap: false),
                        ),
                      ],
                    ),
                  ),

                  // 多张输出图时允许勾选要保存哪几张
                  if (task.outputImageIds.length > 1) ...[
                    SizedBox(
                      height: 60,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        itemCount: task.outputImageIds.length,
                        separatorBuilder: (_, _) => const SizedBox(width: 8),
                        itemBuilder: (_, idx) {
                          final imgId = task.outputImageIds[idx];
                          final picked = selectedImageIds.contains(imgId);
                          return GestureDetector(
                            onTap: () => setModalState(() {
                              if (picked && selectedImageIds.length > 1) {
                                selectedImageIds.remove(imgId);
                              } else {
                                selectedImageIds.add(imgId);
                              }
                            }),
                            child: Stack(
                              children: [
                                Container(
                                  width: 58,
                                  height: 58,
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(
                                      color: picked
                                          ? const Color(0xFF3B82F6)
                                          : theme.dividerColor,
                                      width: picked ? 2 : 1,
                                    ),
                                  ),
                                  clipBehavior: Clip.antiAlias,
                                  child: StoredImageView(
                                    imageId: imgId,
                                    fit: BoxFit.cover,
                                    memCacheWidth: 160,
                                  ),
                                ),
                                Positioned(
                                  top: 3,
                                  right: 3,
                                  child: Container(
                                    width: 18,
                                    height: 18,
                                    decoration: BoxDecoration(
                                      color: picked
                                          ? const Color(0xFF3B82F6)
                                          : Colors.black54,
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                          color: Colors.white, width: 1.2),
                                    ),
                                    child: picked
                                        ? const Icon(Icons.check_rounded,
                                            size: 12, color: Colors.white)
                                        : null,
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

                  if (sortedLibs.length > 5)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: TextField(
                        onChanged: (v) => setModalState(() => search = v),
                        decoration: const InputDecoration(
                          isDense: true,
                          prefixIcon: Icon(Icons.search_rounded, size: 18),
                          hintText: '搜索资料库名称…',
                        ),
                      ),
                    ),

                  const Divider(height: 1),
                  Expanded(
                    child: filteredLibs.isEmpty
                        ? Center(
                            child: Text(
                              sortedLibs.isEmpty
                                  ? '暂无资料库，点击右上角「新建库」即可创建'
                                  : '没有匹配的资料库',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          )
                        : ListView.builder(
                            controller: sc,
                            itemCount: filteredLibs.length,
                            itemBuilder: (_, idx) {
                              final lib = filteredLibs[idx];
                              final checked = selectedLibIds.contains(lib.id);
                              final isRef = refLibSet.contains(lib.id);
                              final alreadyIn = alreadyInLibIds.contains(lib.id);
                              final libAssets =
                                  assetsState.assetsInLibrary(lib.id);
                              final coverId = libAssets.isNotEmpty
                                  ? libAssets.first.imageId
                                  : null;

                              return CheckboxListTile(
                                value: checked,
                                activeColor: const Color(0xFF3B82F6),
                                onChanged: (v) => setModalState(() {
                                  if (v == true) {
                                    selectedLibIds.add(lib.id);
                                  } else {
                                    selectedLibIds.remove(lib.id);
                                  }
                                }),
                                secondary: ClipRRect(
                                  borderRadius: BorderRadius.circular(8),
                                  child: SizedBox(
                                    width: 44,
                                    height: 44,
                                    child: coverId != null
                                        ? StoredImageView(
                                            imageId: coverId,
                                            fit: BoxFit.cover,
                                            memCacheWidth: 120,
                                          )
                                        : Container(
                                            color: theme.colorScheme
                                                .surfaceContainerHighest,
                                            child: Icon(lib.defaultRole.icon,
                                                size: 20),
                                          ),
                                  ),
                                ),
                                title: Row(
                                  children: [
                                    Flexible(
                                      child: Text(
                                        lib.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w600,
                                          fontSize: 14,
                                        ),
                                      ),
                                    ),
                                    if (isRef) ...[
                                      const SizedBox(width: 6),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 5, vertical: 1.5),
                                        decoration: BoxDecoration(
                                          color: const Color(0xFF3B82F6)
                                              .withValues(alpha: 0.16),
                                          borderRadius:
                                              BorderRadius.circular(5),
                                        ),
                                        child: const Text(
                                          '本次引用',
                                          style: TextStyle(
                                            color: Color(0xFF3B82F6),
                                            fontSize: 10,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                      ),
                                    ],
                                    if (alreadyIn) ...[
                                      const SizedBox(width: 5),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 5, vertical: 1.5),
                                        decoration: BoxDecoration(
                                          color: const Color(0xFF10B981)
                                              .withValues(alpha: 0.15),
                                          borderRadius:
                                              BorderRadius.circular(5),
                                        ),
                                        child: const Text(
                                          '已存入',
                                          style: TextStyle(
                                            color: Color(0xFF10B981),
                                            fontSize: 10,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                                subtitle: Text(
                                  [
                                    '${libAssets.length} 张',
                                    lib.defaultRole.shortLabelZh,
                                    if (!GallerySaverService.isDesktop &&
                                        lib.syncToAlbum)
                                      '同步相册「${lib.effectiveAlbumName}」',
                                  ].join(' · '),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 11.5),
                                ),
                              );
                            },
                          ),
                  ),

                  SafeArea(
                    top: false,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                      child: SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: const Color(0xFF3B82F6),
                            foregroundColor: Colors.white,
                          ),
                          onPressed: selectedLibIds.isEmpty ||
                                  selectedImageIds.isEmpty
                              ? null
                              : () async {
                                  final res = await modalRef
                                      .read(referenceAssetsProvider.notifier)
                                      .saveGeneratedOutputsToLibraries(
                                        libraryIds: selectedLibIds.toList(),
                                        outputImageIds:
                                            selectedImageIds.toList(),
                                        prompt: task.prompt,
                                      );
                                  if (ctx.mounted) {
                                    Navigator.of(ctx).pop();
                                  }
                                  if (context.mounted) {
                                    final syncTip = (!GallerySaverService.isDesktop &&
                                            res.syncedToAlbumCount > 0)
                                        ? '，并同步 ${res.syncedToAlbumCount} 张到手机相册'
                                        : '';
                                    AppToast.success(
                                      context,
                                      res.savedCount > 0
                                          ? '已存入 ${selectedLibIds.length} 个资料库（新增 ${res.savedCount} 条$syncTip）'
                                          : '所选资料库中已存在该图片',
                                    );
                                  }
                                },
                          icon: const Icon(Icons.check_rounded, size: 18),
                          label: Text(
                            selectedLibIds.isEmpty
                                ? '请勾选要存入的资料库'
                                : '保存到所选 ${selectedLibIds.length} 个资料库（${selectedImageIds.length} 张图）',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  /// 通用「存入角色/风格资产库」弹窗：支持选已有库或直接新建库
  static Future<ReferenceAssetItem?> showSaveAssetDialog(
    BuildContext context,
    WidgetRef ref, {
    Uint8List? bytes,
    String? storedImageId,
    String mimeType = 'image/png',
    ReferenceImageRole initialRole = ReferenceImageRole.general,
    String? initialNote,
    String suggestedName = '',
  }) async {
    if (!ref.read(referenceAssetsProvider).loaded) {
      await ref.read(referenceAssetsProvider.notifier).load();
    }
    if (!context.mounted) return null;
    final libs = ref.read(referenceAssetsProvider).libraries;
    final nameCtrl = TextEditingController(
      text: suggestedName.trim().isNotEmpty ? suggestedName.trim() : '参考资产',
    );
    final newLibCtrl = TextEditingController();
    final noteCtrl = TextEditingController(text: initialNote ?? '');
    String? selectedLibId = libs.isNotEmpty ? libs.first.id : '__new__';
    var role = initialRole;
    var pinAsRef = true;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) => AlertDialog(
          title: const Text('存入角色 / 风格资料库'),
          content: SingleChildScrollView(
            padding: const EdgeInsets.only(top: 10, bottom: 4),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '目标资产库',
                  style: Theme.of(ctx)
                      .textTheme
                      .labelMedium
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 6),
                DropdownButtonFormField<String>(
                  initialValue: selectedLibId,
                  isExpanded: true,
                  items: [
                    for (final lib in libs)
                      DropdownMenuItem(
                        value: lib.id,
                        child: Text(
                          '${lib.name} (${lib.defaultRole.shortLabelZh})',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    const DropdownMenuItem(
                      value: '__new__',
                      child: Text('+ 新建资产库…'),
                    ),
                  ],
                  onChanged: (v) => setState(() => selectedLibId = v),
                ),
                if (selectedLibId == '__new__') ...[
                  const SizedBox(height: 8),
                  TextField(
                    controller: newLibCtrl,
                    decoration: const InputDecoration(
                      labelText: '新资产库名称',
                      hintText: '如：主角A / 赛博水彩画风',
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(
                    labelText: '图片名称',
                    hintText: '如：正面立绘 / 夜景光影',
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  '参考角色分工',
                  style: Theme.of(ctx)
                      .textTheme
                      .labelMedium
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 8),
                _RoleSelectorGrid(
                  selected: role,
                  onSelected: (r) => setState(() => role = r),
                ),
                const SizedBox(height: 8),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('勾选为参考资产'),
                  subtitle: const Text('引用该库时自动附带此图'),
                  value: pinAsRef,
                  onChanged: (v) => setState(() => pinAsRef = v),
                ),
                TextField(
                  controller: noteCtrl,
                  maxLines: 2,
                  decoration: const InputDecoration(
                    labelText: '可选角色补充说明',
                    hintText: '如：保持蓝色长发与服装细节',
                  ),
                ),
              ],
            ),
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
      ),
    );

    final name = nameCtrl.text.trim();
    final newLibName = newLibCtrl.text.trim();
    final note = noteCtrl.text.trim();
    nameCtrl.dispose();
    newLibCtrl.dispose();
    noteCtrl.dispose();
    if (confirmed != true) return null;

    final notifier = ref.read(referenceAssetsProvider.notifier);
    String targetLibId;
    if (selectedLibId == '__new__' || selectedLibId == null) {
      final createdLib = await notifier.createLibrary(
        name: newLibName.isEmpty ? '默认资产库' : newLibName,
        defaultRole: role,
      );
      targetLibId = createdLib.id;
    } else {
      targetLibId = selectedLibId!;
    }

    if (storedImageId != null && storedImageId.isNotEmpty) {
      return notifier.addAssetFromStoredImageId(
        imageId: storedImageId,
        libraryId: targetLibId,
        name: name.isEmpty ? '参考资产' : name,
        hasCustomName: name.isNotEmpty && name != '参考资产',
        mimeType: mimeType,
        role: role,
        note: note.isEmpty ? null : note,
        selectedAsReference: pinAsRef,
      );
    }
    if (bytes != null) {
      return notifier.addAssetFromBytes(
        bytes: bytes,
        libraryId: targetLibId,
        name: name.isEmpty ? '参考资产' : name,
        hasCustomName: name.isNotEmpty && name != '参考资产',
        mimeType: mimeType,
        role: role,
        note: note.isEmpty ? null : note,
        selectedAsReference: pinAsRef,
      );
    }
    return null;
  }

  /// 将当前 Composer 参考图列表保存为一个可一键复用的套组
  static Future<ReferenceAssetPack?> showSavePackFromDraftsDialog(
    BuildContext context,
    WidgetRef ref,
    List<InputImageDraft> drafts,
  ) async {
    if (drafts.isEmpty) return null;
    final nameCtrl = TextEditingController();
    final descCtrl = TextEditingController();
    final suffixCtrl = TextEditingController();

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('存为风格套组 (${drafts.length} 张图)'),
        content: SingleChildScrollView(
          padding: const EdgeInsets.only(top: 10, bottom: 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtrl,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: '套组名称',
                  hintText: '如：漫画主角 + 复古胶片风格',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: descCtrl,
                decoration: const InputDecoration(
                  labelText: '简介（可选）',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: suffixCtrl,
                maxLines: 2,
                decoration: const InputDecoration(
                  labelText: '默认附加提示词后缀（可选）',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('保存套组'),
          ),
        ],
      ),
    );
    final name = nameCtrl.text.trim();
    final desc = descCtrl.text.trim();
    final suffix = suffixCtrl.text.trim();
    nameCtrl.dispose();
    descCtrl.dispose();
    suffixCtrl.dispose();

    if (ok != true) return null;
    return ref.read(referenceAssetsProvider.notifier).saveDraftsAsPack(
          packName: name.isEmpty ? '参考套组' : name,
          description: desc,
          defaultPromptSuffix: suffix.isEmpty ? null : suffix,
          drafts: drafts,
        );
  }

  /// 选择单张参考图角色与备注的弹窗
  static Future<({ReferenceImageRole role, String? note})?>
      showRolePickerDialog(
    BuildContext context, {
    required ReferenceImageRole currentRole,
    String? currentNote,
  }) async {
    var role = currentRole;
    final noteCtrl = TextEditingController(text: currentNote ?? '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) => AlertDialog(
          title: const Text('设置参考图角色'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '为参考图指定明确分工，发送时会自动生成结构化角色指令：',
                  style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                        color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                      ),
                ),
                const SizedBox(height: 10),
                for (final r in ReferenceImageRole.values)
                  InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () => setState(() => role = r),
                    child: Container(
                      margin: const EdgeInsets.only(bottom: 6),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 8),
                      decoration: BoxDecoration(
                        color: role == r
                            ? Theme.of(ctx)
                                .colorScheme
                                .primary
                                .withValues(alpha: 0.14)
                            : Theme.of(ctx)
                                .colorScheme
                                .surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: role == r
                              ? Theme.of(ctx).colorScheme.primary
                              : Theme.of(ctx).dividerColor,
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(r.icon, size: 18),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              r.labelZh,
                              style: const TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          if (role == r)
                            const Icon(Icons.check_rounded, size: 18),
                        ],
                      ),
                    ),
                  ),
                const SizedBox(height: 8),
                TextField(
                  controller: noteCtrl,
                  maxLines: 2,
                  decoration: const InputDecoration(
                    labelText: '角色补充说明（可选）',
                    hintText: '例如：只保留面部特征，服装自由发挥',
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('确定'),
            ),
          ],
        ),
      ),
    );
    final note = noteCtrl.text.trim();
    noteCtrl.dispose();
    if (ok != true) return null;
    return (role: role, note: note.isEmpty ? null : note);
  }

  @override
  ConsumerState<ReferenceAssetsSheet> createState() =>
      _ReferenceAssetsSheetState();
}

class _ReferenceAssetsSheetState extends ConsumerState<ReferenceAssetsSheet> {
  @override
  Widget build(BuildContext context) {
    return _ReferenceAssetsSheetBody(scrollController: ScrollController());
  }
}

class _ReferenceAssetsSheetBody extends ConsumerStatefulWidget {
  final ScrollController scrollController;

  const _ReferenceAssetsSheetBody({required this.scrollController});

  @override
  ConsumerState<_ReferenceAssetsSheetBody> createState() =>
      _ReferenceAssetsSheetBodyState();
}

class _ReferenceAssetsSheetBodyState
    extends ConsumerState<_ReferenceAssetsSheetBody> {
  static double _lastLibrariesScrollOffset = 0.0;

  final ImagePicker _picker = ImagePicker();
  late final ScrollController _librariesScrollCtrl;
  final ScrollController _detailScrollCtrl = ScrollController();
  final ScrollController _trashScrollCtrl = ScrollController();
  int _tab = 0; // 0 = 角色/风格资产库, 1 = 组合套组
  String? _openedLibraryId;
  bool _showingTrash = false;
  bool _onlyPinnedInDetail = false;
  bool _managingDetailAssets = false;
  final Set<String> _managedAssetIds = <String>{};
  final Set<String> _selectedTrashIds = <String>{};
  bool _deletingFromCloud = false;
  bool _importing = false;
  String _search = '';

  @override
  void initState() {
    super.initState();
    _librariesScrollCtrl = ScrollController(
      initialScrollOffset: _lastLibrariesScrollOffset,
    )..addListener(_onLibrariesScrolled);
    Future.microtask(() {
      if (!ref.read(referenceAssetsProvider).loaded) {
        ref.read(referenceAssetsProvider.notifier).load();
      }
    });
  }

  void _onLibrariesScrolled() {
    if (_librariesScrollCtrl.hasClients) {
      _lastLibrariesScrollOffset = _librariesScrollCtrl.offset;
    }
  }

  void _openLibraryDetail(String libId) {
    if (_detailScrollCtrl.hasClients) {
      _detailScrollCtrl.jumpTo(0);
    }
    setState(() {
      _openedLibraryId = libId;
      _showingTrash = false;
      _onlyPinnedInDetail = false;
      _managingDetailAssets = false;
      _managedAssetIds.clear();
    });
    // 若为桌面直连文件夹，打开详情时自动静默增量同步新增/已删除的图片
    final lib = ref.read(referenceAssetsProvider).libraryById(libId);
    if (lib != null && lib.isLinkedFolder) {
      ref.read(referenceAssetsProvider.notifier).syncLinkedLibrary(libId);
    }
  }

  Future<void> _syncSingleLinkedLibrary(AssetLibrary lib) async {
    if (!lib.isLinkedFolder) return;
    final res =
        await ref.read(referenceAssetsProvider.notifier).syncLinkedLibrary(lib.id);
    if (!mounted) return;
    if (res.missingFolder) {
      AppToast.error(context, '未找到关联文件夹：${lib.linkedFolderPath}');
    } else if (res.added == 0 && res.removed == 0) {
      AppToast.info(context, '文件夹内容已是最新');
    } else {
      final parts = <String>[
        if (res.added > 0) '新增 ${res.added} 张',
        if (res.removed > 0) '清理失效 ${res.removed} 张',
      ];
      AppToast.success(context, '已同步文件夹：${parts.join('，')}');
    }
  }

  Future<void> _syncAllLinkedLibraries() async {
    setState(() => _importing = true);
    try {
      final res =
          await ref.read(referenceAssetsProvider.notifier).syncAllLinkedLibraries();
      if (!mounted) return;
      if (res.syncedLibs == 0) {
        AppToast.info(context, '暂无关联的本地文件夹');
      } else if (res.added == 0 && res.removed == 0 && res.missingFolders == 0) {
        AppToast.success(context, '全部 ${res.syncedLibs} 个直连文件夹均已是最新');
      } else {
        final parts = <String>[
          if (res.added > 0) '新增 ${res.added} 张',
          if (res.removed > 0) '清理 ${res.removed} 张',
          if (res.missingFolders > 0) '${res.missingFolders} 个目录未找到',
        ];
        AppToast.success(context, '同步完成：${parts.join('，')}');
      }
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  void _closeLibraryDetail() {
    setState(() {
      _openedLibraryId = null;
      _onlyPinnedInDetail = false;
      _managingDetailAssets = false;
      _managedAssetIds.clear();
    });
  }

  void _openTrashView() {
    if (_trashScrollCtrl.hasClients) {
      _trashScrollCtrl.jumpTo(0);
    }
    setState(() {
      _showingTrash = true;
      _openedLibraryId = null;
      _managingDetailAssets = false;
      _managedAssetIds.clear();
      _selectedTrashIds.clear();
    });
  }

  void _closeTrashView() {
    setState(() {
      _showingTrash = false;
      _selectedTrashIds.clear();
    });
  }

  void _toggleDetailManagementMode() {
    setState(() {
      _managingDetailAssets = !_managingDetailAssets;
      _managedAssetIds.clear();
    });
  }

  void _exitDetailManagementMode() {
    if (!_managingDetailAssets && _managedAssetIds.isEmpty) return;
    setState(() {
      _managingDetailAssets = false;
      _managedAssetIds.clear();
    });
  }

  /// 普通模式下点击资产图片：全屏放大预览（支持滑动切换与直接设为参考资产）
  Future<void> _openLibraryAssetPreview(
    List<ReferenceAssetItem> items,
    int initialIndex,
  ) async {
    if (items.isEmpty) return;
    final safeIndex = initialIndex.clamp(0, items.length - 1);
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => LightboxScreen(
          imageIds: items.map((a) => a.imageId).toList(),
          referenceAssetIds: items.map((a) => a.id).toList(),
          initialIndex: safeIndex,
          title: items[safeIndex].name,
        ),
      ),
    );
  }

  /// 多选模式下批量设置/取消参考资产
  Future<void> _applyReferenceSelection(
    List<ReferenceAssetItem> items,
    bool select,
  ) async {
    final ids = _managedAssetIds.toList();
    if (ids.isEmpty) return;
    await ref
        .read(referenceAssetsProvider.notifier)
        .setAssetsReferenceSelection(ids, selected: select);
    if (!mounted) return;
    if (_onlyPinnedInDetail && !select && mounted) {
      // 在「参考图」筛选下取消参考后，这些图片会从列表中消失，清空选中避免计数错位
      setState(() => _managedAssetIds.clear());
    }
    AppToast.success(
      context,
      select ? '已设为参考资产 (${ids.length} 张)' : '已取消参考 (${ids.length} 张)',
      icon: select
          ? Icons.bookmark_added_rounded
          : Icons.bookmark_remove_outlined,
    );
  }

  Future<void> _confirmAndMoveSelectedToTrash(List<String> assetIds) async {
    if (assetIds.isEmpty) return;
    final ok = await ConfirmDialog.show(
      context,
      title: '移入回收站',
      content: '确定将选中的 ${assetIds.length} 张资产移入回收站吗？\n\n可在资产库右上角「回收站」中随时找回恢复。',
      confirmLabel: '移入回收站',
      destructive: true,
    );
    if (!ok || !mounted) return;
    final moved = await ref
        .read(referenceAssetsProvider.notifier)
        .deleteAssetsBatch(assetIds, moveToTrash: true);
    if (!mounted) return;
    setState(() {
      _managedAssetIds.removeAll(assetIds);
      if (_managedAssetIds.isEmpty) {
        _managingDetailAssets = false;
      }
    });
    AppToast.success(context, '已将 $moved 张资产移入回收站，可随时找回');
  }

  Future<void> _confirmAndDeleteFromCloud({
    Iterable<String> assetIds = const [],
    Iterable<String> trashIds = const [],
    bool hasLinkedFiles = false,
  }) async {
    final activeList = assetIds.toList();
    final trashList = trashIds.toList();
    final totalCount = {...activeList, ...trashList}.length;
    if (totalCount == 0 || _deletingFromCloud) return;

    final cloudConfig = ref.read(settingsProvider).cloudSync;
    if (!cloudConfig.isConfigured) {
      AppToast.info(
        context,
        '请先在「设置 → 云同步」中配置并启用云同步后，再使用从云端删除',
      );
      return;
    }

    final linkedNote = hasLinkedFiles
        ? '\n• 桌面直连文件夹中的电脑原文件不会被删除'
        : '';
    final ok = await ConfirmDialog.show(
      context,
      title: '从云端删除资产',
      content: '确定从云端永久删除选中的 $totalCount 张资产吗？\n\n'
          '• 本机记录及本机孤立原图将立即删除（不进入回收站）\n'
          '• 云端同步索引与未引用的云端原图将被删除\n'
          '• 所有其他已同步设备在下次同步时也会自动删除这些资产$linkedNote\n\n'
          '此操作不可撤销！',
      confirmLabel: '从云端删除',
      destructive: true,
    );
    if (!ok || !mounted) return;

    setState(() => _deletingFromCloud = true);
    try {
      final res = await ref
          .read(referenceAssetsProvider.notifier)
          .deleteAssetsFromCloudAndLocal(
            assetIds: activeList,
            trashIds: trashList,
          );
      if (!mounted) return;
      setState(() {
        _managedAssetIds.removeAll(activeList);
        _selectedTrashIds.removeAll(trashList);
        if (_managedAssetIds.isEmpty) {
          _managingDetailAssets = false;
        }
      });
      final remoteImgHint = res.deletedRemoteImages > 0
          ? '（清理云端原图 ${res.deletedRemoteImages} 张）'
          : '';
      AppToast.success(
        context,
        '已从云端删除 ${res.deletedLocalAssets} 张资产$remoteImgHint，其他设备下次同步将自动移除',
      );
    } catch (e) {
      if (mounted) {
        AppToast.error(context, '从云端删除失败：$e');
      }
    } finally {
      if (mounted) {
        setState(() => _deletingFromCloud = false);
      }
    }
  }

  String _formatRelativeDeleteTime(int timestampMs) {
    final diff = DateTime.now().millisecondsSinceEpoch - timestampMs;
    if (diff < 60 * 1000) return '刚刚';
    if (diff < 60 * 60 * 1000) return '${diff ~/ (60 * 1000)}分钟前';
    if (diff < 24 * 60 * 60 * 1000) return '${diff ~/ (60 * 60 * 1000)}小时前';
    return '${diff ~/ (24 * 60 * 60 * 1000)}天前';
  }

  @override
  void dispose() {
    _librariesScrollCtrl.removeListener(_onLibrariesScrolled);
    _librariesScrollCtrl.dispose();
    _detailScrollCtrl.dispose();
    _trashScrollCtrl.dispose();
    super.dispose();
  }

  /// 整册相册导入（支持一次勾选一个或多个系统相册，自动按相册名称分库）
  Future<void> _openAlbumMultiImportDialog() async {
    if (!GalleryAlbumService.isSupported) {
      await _importFromDirectory();
      return;
    }
    setState(() => _importing = true);
    List<DevicePhotoAlbum> albums;
    try {
      albums = await GalleryAlbumService.listAlbums();
    } catch (e) {
      if (mounted) {
        setState(() => _importing = false);
        AppToast.error(context, '$e');
      }
      return;
    }
    if (!mounted) return;
    setState(() => _importing = false);

    if (albums.isEmpty) {
      AppToast.info(context, '未在本机相册中发现图片');
      return;
    }

    final selectedBuckets = <String>{};
    var defaultRole = ReferenceImageRole.subject;
    var syncToAlbumOnImport = false;
    var query = '';

    final confirmed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) {
          final filtered = query.trim().isEmpty
              ? albums
              : albums
                  .where((a) =>
                      a.name.toLowerCase().contains(query.trim().toLowerCase()))
                  .toList();
          final totalSelectedPhotos = albums
              .where((a) => selectedBuckets.contains(a.bucketId))
              .fold<int>(0, (sum, a) => sum + a.count);

          return DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.82,
            maxChildSize: 0.94,
            builder: (_, sc) => Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '选择要整册导入的相册',
                              style: Theme.of(ctx)
                                  .textTheme
                                  .titleMedium
                                  ?.copyWith(fontWeight: FontWeight.w700),
                            ),
                            Text(
                              '勾选多个相册将自动按相册名称分别建库',
                              style: Theme.of(ctx)
                                  .textTheme
                                  .labelSmall
                                  ?.copyWith(
                                    color: Theme.of(ctx)
                                        .colorScheme
                                        .onSurfaceVariant,
                                  ),
                            ),
                          ],
                        ),
                      ),
                      TextButton(
                        onPressed: () {
                          Navigator.of(ctx).pop(false);
                          _importFromDirectory();
                        },
                        child: const Text('选文件夹', maxLines: 1, softWrap: false),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: TextField(
                    onChanged: (v) => setModalState(() => query = v),
                    decoration: const InputDecoration(
                      isDense: true,
                      prefixIcon: Icon(Icons.search_rounded, size: 18),
                      hintText: '搜索相册名称…',
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  height: 34,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    children: [
                      const Center(
                        child: Text('默认角色：', style: TextStyle(fontSize: 12)),
                      ),
                      for (final r in ReferenceImageRole.values) ...[
                        ChoiceChip(
                          avatar: Icon(r.icon, size: 14),
                          label: Text(r.shortLabelZh,
                              style: const TextStyle(fontSize: 12)),
                          selected: defaultRole == r,
                          visualDensity: VisualDensity.compact,
                          onSelected: (_) =>
                              setModalState(() => defaultRole = r),
                        ),
                        const SizedBox(width: 6),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                const Divider(height: 1),
                Expanded(
                  child: ListView.builder(
                    controller: sc,
                    itemCount: filtered.length,
                    itemBuilder: (_, idx) {
                      final alb = filtered[idx];
                      final checked = selectedBuckets.contains(alb.bucketId);
                      return CheckboxListTile(
                        value: checked,
                        onChanged: (v) => setModalState(() {
                          if (v == true) {
                            selectedBuckets.add(alb.bucketId);
                          } else {
                            selectedBuckets.remove(alb.bucketId);
                          }
                        }),
                        secondary: ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: alb.coverPath.isNotEmpty &&
                                  File(alb.coverPath).existsSync()
                              ? Image.file(
                                  File(alb.coverPath),
                                  width: 46,
                                  height: 46,
                                  fit: BoxFit.cover,
                                )
                              : Container(
                                  width: 46,
                                  height: 46,
                                  color: Theme.of(ctx)
                                      .colorScheme
                                      .surfaceContainerHighest,
                                  child: const Icon(Icons.photo_album_outlined),
                                ),
                        ),
                        title: Text(
                          alb.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        subtitle: Text('${alb.count} 张图片'),
                      );
                    },
                  ),
                ),
                SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CheckboxListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          controlAffinity: ListTileControlAffinity.leading,
                          value: syncToAlbumOnImport,
                          onChanged: (v) => setModalState(
                            () => syncToAlbumOnImport = v ?? false,
                          ),
                          title: const Text(
                            '同时开启「同步存入对应手机相册」',
                            style: TextStyle(fontSize: 12.5),
                          ),
                        ),
                        SizedBox(
                          width: double.infinity,
                          child: FilledButton.icon(
                            onPressed: selectedBuckets.isEmpty
                                ? null
                                : () => Navigator.of(ctx).pop(true),
                            icon: const Icon(Icons.download_done_rounded,
                                size: 18),
                            label: Text(
                              selectedBuckets.isEmpty
                                  ? '请勾选至少一个相册'
                                  : '导入 ${selectedBuckets.length} 个相册（约 $totalSelectedPhotos 张）',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );

    if (confirmed != true || selectedBuckets.isEmpty || !mounted) return;

    setState(() => _importing = true);
    try {
      final items =
          await GalleryAlbumService.readAlbumImages(selectedBuckets.toList());
      final summary = await ref
          .read(referenceAssetsProvider.notifier)
          .importGroupedByAlbum(
            items,
            cleanupTempFiles: true,
            defaultRole: defaultRole,
            syncToAlbum: syncToAlbumOnImport,
          );
      if (mounted) {
        final dupMsg = summary.skippedDuplicates > 0
            ? '，跳过 ${summary.skippedDuplicates} 张重复'
            : '';
        AppToast.success(
          context,
          '已按相册导入 ${summary.librariesAffected} 个库（共 ${summary.addedCount} 张$dupMsg）',
        );
      }
    } catch (e) {
      if (mounted) AppToast.error(context, '导入相册失败：$e');
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  /// 桌面端/本地文件夹批量导入：
  /// 1. 在 Windows 上调用原生多选文件夹对话框，支持按住 Ctrl / Shift 一次选中多个文件夹；
  /// 2. 自动扫描所选文件夹及其子文件夹并按目录分组，弹出预览勾选列表（支持「+ 继续添加文件夹」跨目录累加与默认角色选择）。
  Future<void> _importFromDirectory() async {
    try {
      final pickedDirs = await GalleryAlbumService.pickMultipleDirectories(
        title: '选择一个或多个文件夹（按住 Ctrl / Shift 可多选）',
      );
      if (pickedDirs.isEmpty || !mounted) return;

      setState(() => _importing = true);
      final initialAlbums =
          await GalleryAlbumService.scanDirectoriesAsAlbums(pickedDirs);
      if (!mounted) return;
      setState(() => _importing = false);

      if (initialAlbums.isEmpty) {
        AppToast.info(context, '所选文件夹内未找到图片文件');
        return;
      }

      await _openDesktopFolderBatchImportSheet(initialAlbums);
    } catch (e) {
      if (mounted) AppToast.error(context, '读取文件夹失败：$e');
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  /// 桌面端批量文件夹勾选与确认导入弹窗（支持继续追加多个文件夹、搜索、全选/反选与设置默认角色）
  Future<void> _openDesktopFolderBatchImportSheet(
    List<LocalFolderAlbum> initialAlbums,
  ) async {
    final albumMap = <String, LocalFolderAlbum>{
      for (final a in initialAlbums) a.dirPath.toLowerCase(): a,
    };
    final selectedKeys = <String>{...albumMap.keys};
    var defaultRole = ReferenceImageRole.subject;
    var query = '';
    var addingMore = false;

    final confirmed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: const BoxConstraints(maxWidth: 820),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) {
          final theme = Theme.of(ctx);
          final allAlbums = albumMap.values.toList()
            ..sort(
              (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
            );
          final kw = query.trim().toLowerCase();
          final filtered = kw.isEmpty
              ? allAlbums
              : allAlbums
                  .where(
                    (a) =>
                        a.name.toLowerCase().contains(kw) ||
                        a.dirPath.toLowerCase().contains(kw),
                  )
                  .toList();
          final totalSelectedPhotos = allAlbums
              .where((a) => selectedKeys.contains(a.dirPath.toLowerCase()))
              .fold<int>(0, (sum, a) => sum + a.count);

          Future<void> addMoreFolders() async {
            setModalState(() => addingMore = true);
            try {
              final moreDirs =
                  await GalleryAlbumService.pickMultipleDirectories(
                title: '继续添加更多文件夹（按住 Ctrl / Shift 可多选）',
              );
              if (moreDirs.isEmpty) return;
              final scanned =
                  await GalleryAlbumService.scanDirectoriesAsAlbums(moreDirs);
              if (scanned.isEmpty) {
                if (ctx.mounted) {
                  AppToast.info(ctx, '新选择的文件夹内未找到图片文件');
                }
                return;
              }
              setModalState(() {
                for (final a in scanned) {
                  final key = a.dirPath.toLowerCase();
                  albumMap[key] = a;
                  selectedKeys.add(key);
                }
              });
            } finally {
              if (ctx.mounted) {
                setModalState(() => addingMore = false);
              }
            }
          }

          return DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.82,
            minChildSize: 0.5,
            maxChildSize: 0.94,
            builder: (_, sc) => Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 12, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '批量关联文件夹 (${allAlbums.length})',
                              style: theme.textTheme.titleMedium
                                  ?.copyWith(fontWeight: FontWeight.w700),
                            ),
                            Text(
                              '直接引用本地文件夹（零复制不占额外空间），自动按文件夹名建库并支持同步',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      FilledButton.tonalIcon(
                        style: FilledButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                        ),
                        onPressed: addingMore ? null : addMoreFolders,
                        icon: addingMore
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.create_new_folder_outlined,
                                size: 16),
                        label: const Text(
                          '继续添加',
                          maxLines: 1,
                          softWrap: false,
                        ),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          onChanged: (v) => setModalState(() => query = v),
                          decoration: const InputDecoration(
                            isDense: true,
                            prefixIcon: Icon(Icons.search_rounded, size: 18),
                            hintText: '搜索文件夹名称或路径…',
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      TextButton(
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                        ),
                        onPressed: () {
                          setModalState(() {
                            if (selectedKeys.length == allAlbums.length) {
                              selectedKeys.clear();
                            } else {
                              selectedKeys
                                ..clear()
                                ..addAll(albumMap.keys);
                            }
                          });
                        },
                        child: Text(
                          selectedKeys.length == allAlbums.length
                              ? '取消全选'
                              : '全选',
                          maxLines: 1,
                          softWrap: false,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  height: 34,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    children: [
                      const Center(
                        child: Text('默认角色：', style: TextStyle(fontSize: 12)),
                      ),
                      for (final r in ReferenceImageRole.values) ...[
                        ChoiceChip(
                          avatar: Icon(r.icon, size: 14),
                          label: Text(r.shortLabelZh,
                              style: const TextStyle(fontSize: 12)),
                          selected: defaultRole == r,
                          visualDensity: VisualDensity.compact,
                          onSelected: (_) =>
                              setModalState(() => defaultRole = r),
                        ),
                        const SizedBox(width: 6),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 6),
                const Divider(height: 1),
                Expanded(
                  child: ListView.builder(
                    controller: sc,
                    itemCount: filtered.length,
                    itemBuilder: (_, idx) {
                      final album = filtered[idx];
                      final key = album.dirPath.toLowerCase();
                      final checked = selectedKeys.contains(key);
                      return CheckboxListTile(
                        value: checked,
                        onChanged: (v) => setModalState(() {
                          if (v == true) {
                            selectedKeys.add(key);
                          } else {
                            selectedKeys.remove(key);
                          }
                        }),
                        secondary: ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: SizedBox(
                            width: 48,
                            height: 48,
                            child: Image.file(
                              File(album.coverPath),
                              fit: BoxFit.cover,
                              cacheWidth: 120,
                              errorBuilder: (_, _, _) => Container(
                                color:
                                    theme.colorScheme.surfaceContainerHighest,
                                child: const Icon(Icons.folder_outlined,
                                    size: 20),
                              ),
                            ),
                          ),
                        ),
                        title: Text(
                          album.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        subtitle: Text(
                          '${album.count} 张图片 · ${album.dirPath}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 11.5),
                        ),
                      );
                    },
                  ),
                ),
                SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                    child: SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: selectedKeys.isEmpty
                            ? null
                            : () => Navigator.of(ctx).pop(true),
                        icon: const Icon(Icons.link_rounded, size: 18),
                        label: Text(
                          selectedKeys.isEmpty
                              ? '请勾选要关联的文件夹'
                              : '直接引用 ${selectedKeys.length} 个文件夹（共 $totalSelectedPhotos 张图）',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );

    if (confirmed != true || selectedKeys.isEmpty || !mounted) return;

    setState(() => _importing = true);
    try {
      final selectedAlbums = <LocalFolderAlbum>[
        for (final key in selectedKeys)
          if (albumMap[key] != null) albumMap[key]!,
      ];
      if (selectedAlbums.isEmpty) return;

      final summary = await ref
          .read(referenceAssetsProvider.notifier)
          .linkLocalFolderAlbums(
            selectedAlbums,
            defaultRole: defaultRole,
          );
      if (mounted) {
        final dupMsg = summary.skippedDuplicates > 0
            ? '，保留已有 ${summary.skippedDuplicates} 张'
            : '';
        AppToast.success(
          context,
          '已直接关联 ${summary.librariesAffected} 个本地文件夹（新增引用 ${summary.addedCount} 张$dupMsg）',
        );
      }
    } catch (e) {
      if (mounted) AppToast.error(context, '关联文件夹失败：$e');
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  /// 向指定资产库内追加多张相册图片
  Future<void> _importImagesIntoLibrary(AssetLibrary lib) async {
    try {
      final files = await _picker.pickMultiImage();
      if (files.isEmpty || !mounted) return;
      var added = 0;
      for (final f in files) {
        final bytes = await f.readAsBytes();
        await ref.read(referenceAssetsProvider.notifier).addAssetFromBytes(
              bytes: bytes,
              libraryId: lib.id,
              mimeType: ImageUtils.detectMimeFromBytes(bytes),
              name: f.name.replaceAll(RegExp(r'\.[^.]+$'), ''),
              role: lib.defaultRole,
              selectedAsReference:
                  ref.read(referenceAssetsProvider).selectedReferencesInLibrary(lib.id).isEmpty &&
                      added == 0,
            );
        added++;
      }
      if (mounted) {
        AppToast.success(context, '已向「${lib.name}」导入 $added 张图片');
      }
    } catch (e) {
      if (mounted) AppToast.error(context, '导入失败：$e');
    }
  }

  /// 创建或编辑单个资料库的设置（含：默认角色、附加提示词、「自动存入生成图」与「同步到手机相册」开关）
  Future<void> _showLibrarySettingsDialog({AssetLibrary? existing}) async {
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final noteCtrl = TextEditingController(text: existing?.roleNote ?? '');
    final suffixCtrl =
        TextEditingController(text: existing?.defaultPromptSuffix ?? '');
    var role = existing?.defaultRole ?? ReferenceImageRole.subject;
    var autoSave = existing?.autoSaveGenerated ?? false;
    var syncToAlbum = existing?.syncToAlbum ?? false;

    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) {
          final targetAlbumPreview = existing?.isFromAlbum == true
              ? existing!.sourceAlbumName!.trim()
              : (nameCtrl.text.trim().isNotEmpty
                  ? nameCtrl.text.trim()
                  : '资料库同名相册');
          return AlertDialog(
            title: Text(existing == null ? '新建角色 / 风格资料库' : '资料库设置'),
            content: SizedBox(
              width: 340,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '资料库名称',
                      style: Theme.of(ctx)
                          .textTheme
                          .labelMedium
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 6),
                    TextField(
                      controller: nameCtrl,
                      autofocus: existing == null,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        hintText: '如：主角蕾姆 / 胶片水彩画风',
                        isDense: true,
                      ),
                    ),
                    if (existing?.isLinkedFolder == true) ...[
                      const SizedBox(height: 10),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: Theme.of(ctx)
                              .colorScheme
                              .surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: Theme.of(ctx).dividerColor,
                          ),
                        ),
                        child: Row(
                          children: [
                            const Icon(
                              Icons.link_rounded,
                              size: 16,
                              color: Color(0xFF10B981),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text(
                                    '直连本地文件夹（不复制原图）',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  Text(
                                    existing!.linkedFolderPath!,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: Theme.of(ctx)
                                        .textTheme
                                        .labelSmall
                                        ?.copyWith(
                                          color: Theme.of(ctx)
                                              .colorScheme
                                              .onSurfaceVariant,
                                        ),
                                  ),
                                ],
                              ),
                            ),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              tooltip: '打开文件夹',
                              icon: const Icon(
                                Icons.folder_open_rounded,
                                size: 18,
                              ),
                              onPressed: () => GallerySaverService.openDirectory(
                                existing.linkedFolderPath!,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 14),
                    Text(
                      '默认参考角色分工',
                      style: Theme.of(ctx)
                          .textTheme
                          .labelMedium
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 8),
                    _RoleSelectorGrid(
                      selected: role,
                      onSelected: (r) => setState(() => role = r),
                    ),
                    const SizedBox(height: 10),
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text(
                        '自动存入生成图到此资料库',
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
                      subtitle: Text(
                        existing?.isLinkedFolder == true
                            ? '仅引用本库（或多库中仅本库开启）时，成图将直接写入关联本地文件夹并同步归档。'
                            : '仅引用本库（或多库中仅本库开启）时自动存入成图；若多个引用库均开启，则不自动存入，可点击任务卡片蓝色按钮自选。',
                      ),
                      value: autoSave,
                      onChanged: (v) => setState(() => autoSave = v),
                    ),
                    if (!GallerySaverService.isDesktop)
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text(
                          '同步保存到手机相册',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                        subtitle: Text(
                          existing?.isFromAlbum == true
                              ? '来自手机相册「$targetAlbumPreview」：开启后，存入本库的成图也会同步写入该手机相册。'
                              : '开启后，存入本库的成图会同步保存到手机相册「$targetAlbumPreview」。',
                        ),
                        value: syncToAlbum,
                        onChanged: (v) => setState(() => syncToAlbum = v),
                      ),
                    const SizedBox(height: 10),
                    Text(
                      '角色补充说明（可选）',
                      style: Theme.of(ctx)
                          .textTheme
                          .labelMedium
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 6),
                    TextField(
                      controller: noteCtrl,
                      maxLines: 2,
                      decoration: const InputDecoration(
                        hintText: '如：严格保持人物五官、发型和服装配色',
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      '引用时附加提示词（可选）',
                      style: Theme.of(ctx)
                          .textTheme
                          .labelMedium
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 6),
                    TextField(
                      controller: suffixCtrl,
                      maxLines: 2,
                      decoration: const InputDecoration(
                        hintText: '如：masterpiece, cinematic lighting',
                        isDense: true,
                      ),
                    ),
                    if (existing != null &&
                        ref.read(referenceAssetsProvider).libraries.length >= 2) ...[
                      const SizedBox(height: 14),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          onPressed: () => Navigator.of(ctx).pop('merge'),
                          icon: const Icon(Icons.merge_rounded, size: 17),
                          label: const Text('合并到其他参考库（去重）'),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              if (existing != null)
                TextButton(
                  onPressed: () => Navigator.of(ctx).pop('delete'),
                  child: Text(
                    existing.isLinkedFolder ? '取消关联' : '删除库',
                    style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                  ),
                ),
              TextButton(
                onPressed: () => Navigator.of(ctx).pop('cancel'),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(ctx).pop('save'),
                child: const Text('保存'),
              ),
            ],
          );
        },
      ),
    );

    final name = nameCtrl.text.trim();
    final note = noteCtrl.text.trim();
    final suffix = suffixCtrl.text.trim();
    nameCtrl.dispose();
    noteCtrl.dispose();
    suffixCtrl.dispose();

    if (!mounted || action == null || action == 'cancel') return;

    if (action == 'merge' && existing != null) {
      await _showMergeLibrariesDialog(initialSourceLibraryId: existing.id);
      return;
    }

    if (action == 'delete' && existing != null) {
      final ok = await ConfirmDialog.show(
        context,
        title: existing.isLinkedFolder ? '取消关联文件夹' : '删除资产库',
        content: existing.isLinkedFolder
            ? '确定取消关联「${existing.name}」吗？\n仅移除本应用中的引用记录（移入回收站），不会删除电脑上的原始文件夹和图片。'
            : '确定删除资产库「${existing.name}」吗？\n库内资产会移入本机「回收站」，可随时找回恢复（已生成任务中的图片不受影响）。',
        confirmLabel: existing.isLinkedFolder ? '取消关联' : '删除',
        destructive: true,
      );
      if (ok && mounted) {
        final hadAssets = ref
            .read(referenceAssetsProvider)
            .assetsInLibrary(existing.id)
            .isNotEmpty;
        await ref
            .read(referenceAssetsProvider.notifier)
            .deleteLibrary(existing.id);
        if (_openedLibraryId == existing.id) {
          setState(() {
            _openedLibraryId = null;
            _managingDetailAssets = false;
            _managedAssetIds.clear();
          });
        }
        if (mounted) {
          AppToast.success(
            context,
            existing.isLinkedFolder
                ? '已取消文件夹关联（原文件保留）'
                : (hadAssets ? '已删除资产库，库内资产已移入回收站' : '已删除资产库'),
          );
        }
      }
      return;
    }

    if (action == 'save') {
      if (existing == null) {
        final created = await ref
            .read(referenceAssetsProvider.notifier)
            .createLibrary(
              name: name.isEmpty ? '未命名资产库' : name,
              defaultRole: role,
              roleNote: note.isEmpty ? null : note,
              defaultPromptSuffix: suffix.isEmpty ? null : suffix,
              autoSaveGenerated: autoSave,
              syncToAlbum: syncToAlbum,
            );
        if (mounted) {
          AppToast.success(context, '已创建资料库「${created.name}」');
        }
      } else {
        await ref.read(referenceAssetsProvider.notifier).updateLibrary(
              existing.copyWith(
                name: name.isEmpty ? existing.name : name,
                defaultRole: role,
                roleNote: note.isEmpty ? null : note,
                clearRoleNote: note.isEmpty,
                defaultPromptSuffix: suffix.isEmpty ? null : suffix,
                clearPromptSuffix: suffix.isEmpty,
                autoSaveGenerated: autoSave,
                syncToAlbum: syncToAlbum,
              ),
            );
        if (mounted) AppToast.success(context, '已保存资料库设置');
      }
    }
  }

  /// 去重合并两个参考库弹窗
  Future<void> _showMergeLibrariesDialog({
    String? initialSourceLibraryId,
    String? initialTargetLibraryId,
  }) async {
    final assetsState = ref.read(referenceAssetsProvider);
    if (assetsState.libraries.length < 2) {
      AppToast.info(context, '至少需要两个参考库才能合并');
      return;
    }
    final summary = await showDialog<LibraryMergeSummary>(
      context: context,
      builder: (_) => _MergeLibrariesDialog(
        initialSourceLibraryId: initialSourceLibraryId,
        initialTargetLibraryId: initialTargetLibraryId,
      ),
    );
    if (summary == null || !mounted) return;
    if (_openedLibraryId == summary.sourceLibraryId && summary.sourceDeleted) {
      setState(() {
        _openedLibraryId = summary.targetLibraryId;
        _managingDetailAssets = false;
        _managedAssetIds.clear();
      });
    }
    final dupPart =
        summary.duplicateCount > 0 ? '，去重 ${summary.duplicateCount} 张' : '';
    final syncPart = (!GallerySaverService.isDesktop &&
            summary.syncedToAlbumCount > 0)
        ? '，同步相册 ${summary.syncedToAlbumCount} 张'
        : '';
    final sourcePart = summary.sourceDeleted ? '（已删除来源库）' : '（已保留来源库）';
    AppToast.success(
      context,
      '已将「${summary.sourceLibraryName}」合并到「${summary.targetLibraryName}」：'
      '新增 ${summary.addedCount} 张$dupPart$syncPart$sourcePart',
      icon: Icons.merge_rounded,
    );
  }

  /// 引用某个资产库（仅附带已勾选为「参考资产」的图片）
  Future<void> _mountLibrary(AssetLibrary lib) async {
    final refs = ref
        .read(referenceAssetsProvider)
        .selectedReferencesInLibrary(lib.id);
    if (refs.isEmpty) {
      setState(() => _openedLibraryId = lib.id);
      AppToast.info(context, '请先进入「${lib.name}」点击右上角「多选」设为参考资产');
      return;
    }
    final count = await ref
        .read(referenceAssetsProvider.notifier)
        .mountLibraryToComposer(lib);
    if (mounted) {
      final autoHint = lib.autoSaveGenerated ? ' · 成图自动存入' : '';
      AppToast.success(
        context,
        '已引用「${lib.name}」的 $count 张参考图$autoHint',
        icon: Icons.auto_awesome_motion_rounded,
      );
      Navigator.of(context).pop();
    }
  }

  Future<void> _editSingleAsset(ReferenceAssetItem asset) async {
    final nameCtrl =
        TextEditingController(text: asset.hasCustomName ? asset.name : '');
    final noteCtrl = TextEditingController(text: asset.note ?? '');
    var role = asset.role;
    var pinAsRef = asset.selectedAsReference;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) => AlertDialog(
          title: const Text('编辑单张图片'),
          content: SizedBox(
            width: 340,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '图片自定义名称（可选）',
                    style: Theme.of(ctx)
                        .textTheme
                        .labelMedium
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 6),
                  TextField(
                    controller: nameCtrl,
                    decoration: const InputDecoration(
                      hintText: '留空则引用时自动显示为「资料库名」或「资料库名·1」',
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    '参考角色分工',
                    style: Theme.of(ctx)
                        .textTheme
                        .labelMedium
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 8),
                  _RoleSelectorGrid(
                    selected: role,
                    onSelected: (r) => setState(() => role = r),
                  ),
                  const SizedBox(height: 6),
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('勾选为参考资产'),
                    value: pinAsRef,
                    onChanged: (v) => setState(() => pinAsRef = v),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '角色补充说明（可选）',
                    style: Theme.of(ctx)
                        .textTheme
                        .labelMedium
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 6),
                  TextField(
                    controller: noteCtrl,
                    maxLines: 2,
                    decoration: const InputDecoration(
                      hintText: '如：只保留发型与配色特征',
                      isDense: true,
                    ),
                  ),
                ],
              ),
            ),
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
      ),
    );
    final name = nameCtrl.text.trim();
    final note = noteCtrl.text.trim();
    nameCtrl.dispose();
    noteCtrl.dispose();
    if (ok == true) {
      await ref.read(referenceAssetsProvider.notifier).updateAsset(
            asset.copyWith(
              name: name.isEmpty ? asset.name : name,
              hasCustomName: name.isNotEmpty,
              role: role,
              selectedAsReference: pinAsRef,
              note: note.isEmpty ? null : note,
              clearNote: note.isEmpty,
            ),
          );
      if (mounted) AppToast.success(context, '已保存图片信息');
    }
  }

  Future<void> _createOrEditPack({ReferenceAssetPack? existing}) async {
    final state = ref.read(referenceAssetsProvider);
    if (state.assets.isEmpty) {
      AppToast.info(context, '请先导入至少一张角色或风格资产');
      return;
    }
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final descCtrl = TextEditingController(text: existing?.description ?? '');
    final suffixCtrl =
        TextEditingController(text: existing?.defaultPromptSuffix ?? '');
    final selectedIds = <String>{...(existing?.assetIds ?? const [])};

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) => AlertDialog(
          title: Text(existing == null ? '新建组合套组' : '编辑组合套组'),
          content: SizedBox(
            width: 340,
            child: SingleChildScrollView(
              padding: const EdgeInsets.only(top: 10, bottom: 4),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    controller: nameCtrl,
                    decoration: const InputDecoration(labelText: '套组名称'),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: descCtrl,
                    decoration: const InputDecoration(labelText: '简介（可选）'),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: suffixCtrl,
                    maxLines: 2,
                    decoration: const InputDecoration(labelText: '附加提示词（可选）'),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    '勾选包含的资产 (${selectedIds.length})',
                    style: Theme.of(ctx)
                        .textTheme
                        .labelMedium
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 6),
                  for (final a in state.assets)
                    CheckboxListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      value: selectedIds.contains(a.id),
                      onChanged: (v) => setState(() {
                        if (v == true) {
                          selectedIds.add(a.id);
                        } else {
                          selectedIds.remove(a.id);
                        }
                      }),
                      secondary: ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: SizedBox(
                          width: 36,
                          height: 36,
                          child: StoredImageView(
                            imageId: a.imageId,
                            fit: BoxFit.cover,
                            memCacheWidth: 100,
                          ),
                        ),
                      ),
                      title: Text(
                        a.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        '${state.libraryById(a.libraryId)?.name ?? ''} · ${a.role.shortLabelZh}',
                        style: const TextStyle(fontSize: 11),
                      ),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: selectedIds.isEmpty
                  ? null
                  : () => Navigator.of(ctx).pop(true),
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );

    final name = nameCtrl.text.trim();
    final desc = descCtrl.text.trim();
    final suffix = suffixCtrl.text.trim();
    nameCtrl.dispose();
    descCtrl.dispose();
    suffixCtrl.dispose();

    if (ok == true && selectedIds.isNotEmpty) {
      final pack = existing != null
          ? existing.copyWith(
              name: name.isEmpty ? existing.name : name,
              description: desc,
              assetIds: selectedIds.toList(),
              defaultPromptSuffix: suffix.isEmpty ? null : suffix,
              clearPromptSuffix: suffix.isEmpty,
            )
          : ReferenceAssetPack(
              id: 'pack_${DateTime.now().millisecondsSinceEpoch}',
              name: name.isEmpty ? '未命名套组' : name,
              description: desc,
              assetIds: selectedIds.toList(),
              defaultPromptSuffix: suffix.isEmpty ? null : suffix,
              createdAt: DateTime.now().millisecondsSinceEpoch,
            );
      await ref.read(referenceAssetsProvider.notifier).upsertPack(pack);
      if (mounted) AppToast.success(context, '已保存套组「${pack.name}」');
    }
  }

  /// 单个资产库详情视图：勾选哪些图作为参考资产、管理自动存入开关与一键引用
  Widget _buildLibraryDetail(
    BuildContext context,
    ReferenceAssetsState state,
    AssetLibrary lib,
  ) {
    final theme = Theme.of(context);
    final allItems = state.assetsInLibrary(lib.id);
    final pinnedItems =
        allItems.where((a) => a.selectedAsReference).toList();
    final visibleItems = _onlyPinnedInDetail ? pinnedItems : allItems;

    return Column(
      children: [
        Center(
          child: Container(
            width: 38,
            height: 4,
            margin: const EdgeInsets.only(top: 10, bottom: 6),
            decoration: BoxDecoration(
              color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.35),
              borderRadius: BorderRadius.circular(4),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 12, 6),
          child: Row(
            children: [
              IconButton(
                tooltip: '返回资料库列表',
                icon: const Icon(Icons.arrow_back_rounded),
                onPressed: _closeLibraryDetail,
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            lib.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleMedium
                                ?.copyWith(fontWeight: FontWeight.w700),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: theme.dividerColor),
                          ),
                          child: Text(
                            lib.defaultRole.shortLabelZh,
                            style: const TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                    Text(
                      [
                        '共 ${allItems.length} 张',
                        '参考 ${pinnedItems.length} 张',
                        if (lib.isLinkedFolder) '直连文件夹',
                        if (lib.autoSaveGenerated) '自动存已开',
                        if (!GallerySaverService.isDesktop && lib.syncToAlbum)
                          '同步相册',
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              if (!_managingDetailAssets && lib.isLinkedFolder) ...[
                IconButton(
                  tooltip: '刷新文件夹（同步新增/删除）',
                  icon: const Icon(Icons.refresh_rounded, size: 20),
                  onPressed: () => _syncSingleLinkedLibrary(lib),
                ),
                IconButton(
                  tooltip: '打开关联文件夹',
                  icon: const Icon(Icons.folder_open_rounded, size: 20),
                  onPressed: () =>
                      GallerySaverService.openDirectory(lib.linkedFolderPath!),
                ),
              ],
              if (!_managingDetailAssets)
                IconButton(
                  tooltip: lib.isLinkedFolder ? '添加图片到该文件夹' : '添加图片到此库',
                  icon: const Icon(Icons.add_photo_alternate_outlined),
                  onPressed: () => _importImagesIntoLibrary(lib),
                ),
              if (!_managingDetailAssets)
                IconButton(
                  tooltip: '资产库设置',
                  icon: const Icon(Icons.settings_outlined),
                  onPressed: () => _showLibrarySettingsDialog(existing: lib),
                ),
              const SizedBox(width: 4),
              Tooltip(
                message: _managingDetailAssets ? '完成多选' : '多选',
                child: _managingDetailAssets
                    ? FilledButton.icon(
                        style: FilledButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          minimumSize: const Size(0, 36),
                          backgroundColor: theme.colorScheme.primary,
                          foregroundColor: theme.colorScheme.onPrimary,
                          textStyle: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        onPressed: _toggleDetailManagementMode,
                        icon: const Icon(Icons.done_rounded, size: 16),
                        label: const Text('完成'),
                      )
                    : FilledButton.tonalIcon(
                        style: FilledButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          minimumSize: const Size(0, 36),
                          textStyle: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        onPressed: allItems.isEmpty
                            ? null
                            : _toggleDetailManagementMode,
                        icon: const Icon(Icons.checklist_rounded, size: 16),
                        label: const Text('多选'),
                      ),
              ),
            ],
          ),
        ),

        // 快捷筛选条 / 多选操作条
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 12, 8),
          child: _managingDetailAssets
              ? Row(
                  children: [
                    Expanded(
                      child: Text(
                        _managedAssetIds.isEmpty
                            ? '点击图片勾选 · 共 ${visibleItems.length} 张'
                            : '已选 ${_managedAssetIds.length} / ${visibleItems.length} 张',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (visibleItems.any((a) => a.selectedAsReference))
                      TextButton(
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                        ),
                        onPressed: () {
                          setState(() {
                            _managedAssetIds
                              ..clear()
                              ..addAll(visibleItems
                                  .where((a) => a.selectedAsReference)
                                  .map((a) => a.id));
                          });
                        },
                        child: const Text('选参考图', style: TextStyle(fontSize: 12)),
                      ),
                    TextButton(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                      ),
                      onPressed: visibleItems.isEmpty
                          ? null
                          : () {
                              setState(() {
                                final allVisibleSelected = visibleItems
                                    .every((a) => _managedAssetIds.contains(a.id));
                                if (allVisibleSelected) {
                                  _managedAssetIds.clear();
                                } else {
                                  _managedAssetIds
                                    ..clear()
                                    ..addAll(visibleItems.map((a) => a.id));
                                }
                              });
                            },
                      child: Text(
                        visibleItems.isNotEmpty &&
                                visibleItems.every(
                                    (a) => _managedAssetIds.contains(a.id))
                            ? '取消全选'
                            : '全选',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ],
                )
              : Row(
                  children: [
                    Expanded(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            ChoiceChip(
                              label: Text('全部 (${allItems.length})',
                                  style: const TextStyle(fontSize: 12)),
                              selected: !_onlyPinnedInDetail,
                              visualDensity: VisualDensity.compact,
                              onSelected: (_) =>
                                  setState(() => _onlyPinnedInDetail = false),
                            ),
                            const SizedBox(width: 6),
                            ChoiceChip(
                              label: Text('参考图 (${pinnedItems.length})',
                                  style: const TextStyle(fontSize: 12)),
                              selected: _onlyPinnedInDetail,
                              visualDensity: VisualDensity.compact,
                              onSelected: (_) =>
                                  setState(() => _onlyPinnedInDetail = true),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
        ),

        Expanded(
          child: visibleItems.isEmpty
              ? Center(
                  child: Text(
                    _onlyPinnedInDetail
                        ? '尚未勾选任何参考资产，请切回「全部」后点击右上角「多选」勾选'
                        : '该资产库暂无图片，点击右上角「+」导入图片',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                )
              : LayoutBuilder(
                  builder: (context, constraints) {
                    final cols = constraints.maxWidth >= 780
                        ? 5
                        : (constraints.maxWidth >= 520 ? 4 : 3);
                    return GridView.builder(
                      controller: _detailScrollCtrl,
                      scrollCacheExtent: const ScrollCacheExtent.pixels(640),
                      addAutomaticKeepAlives: false,
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: cols,
                        crossAxisSpacing: 8,
                        mainAxisSpacing: 8,
                        childAspectRatio: 0.88,
                      ),
                      itemCount: visibleItems.length,
                      itemBuilder: (_, idx) {
                        final asset = visibleItems[idx];
                        final selected = asset.selectedAsReference;
                        final managedSelected =
                            _managedAssetIds.contains(asset.id);
                        final isHighlighted =
                            _managingDetailAssets && managedSelected;
                        final highlightColor = theme.colorScheme.primary;
                        final highlightFg = theme.colorScheme.onPrimary;
                        return RepaintBoundary(
                          child: GestureDetector(
                            key: ValueKey('library-asset-${asset.id}'),
                            behavior: HitTestBehavior.opaque,
                            onTap: () {
                              if (_managingDetailAssets) {
                                setState(() {
                                  if (managedSelected) {
                                    _managedAssetIds.remove(asset.id);
                                  } else {
                                    _managedAssetIds.add(asset.id);
                                  }
                                });
                              } else {
                                // 普通模式：点击图片放大预览，不再直接勾选
                                _openLibraryAssetPreview(visibleItems, idx);
                              }
                            },
                            onLongPress: _managingDetailAssets
                                ? null
                                : () => _showAssetContextMenu(asset),
                            onSecondaryTap: _managingDetailAssets
                                ? null
                                : () => _showAssetContextMenu(asset),
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 160),
                              curve: Curves.easeOut,
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: isHighlighted
                                      ? highlightColor
                                      : theme.dividerColor,
                                  width: isHighlighted ? 2.2 : 1,
                                ),
                              ),
                              clipBehavior: Clip.antiAlias,
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  StoredImageView(
                                    imageId: asset.imageId,
                                    fit: BoxFit.cover,
                                    memCacheWidth: 260,
                                  ),
                                  // 多选模式下右上角显示勾选角标
                                  if (_managingDetailAssets)
                                    Positioned(
                                      top: 5,
                                      right: 5,
                                      child: AnimatedContainer(
                                        duration:
                                            const Duration(milliseconds: 160),
                                        curve: Curves.easeOut,
                                        width: 22,
                                        height: 22,
                                        decoration: BoxDecoration(
                                          color: isHighlighted
                                              ? highlightColor
                                              : Colors.black
                                                  .withValues(alpha: 0.55),
                                          shape: BoxShape.circle,
                                          border: Border.all(
                                            color: Colors.white,
                                            width: 1.5,
                                          ),
                                        ),
                                        child: isHighlighted
                                            ? Icon(
                                                Icons.check_rounded,
                                                size: 14,
                                                color: highlightFg,
                                              )
                                            : null,
                                      ),
                                    ),
                                  // 左下角标记（参考 / 自动存入成图）
                                  Positioned(
                                    bottom: 4,
                                    left: 4,
                                    right: 4,
                                    child: Row(
                                      children: [
                                        if (selected)
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 5, vertical: 1.5),
                                            decoration: BoxDecoration(
                                              color: Colors.black
                                                  .withValues(alpha: 0.8),
                                              borderRadius:
                                                  BorderRadius.circular(5),
                                            ),
                                            child: const Text(
                                              '参考',
                                              style: TextStyle(
                                                color: Colors.white,
                                                fontSize: 9.5,
                                                fontWeight: FontWeight.w700,
                                              ),
                                            ),
                                          ),
                                        if (asset.isGeneratedOutput) ...[
                                          if (selected) const SizedBox(width: 4),
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 5, vertical: 1.5),
                                            decoration: BoxDecoration(
                                              color: Colors.black
                                                  .withValues(alpha: 0.72),
                                              borderRadius:
                                                  BorderRadius.circular(5),
                                            ),
                                            child: const Text(
                                              '成图',
                                              style: TextStyle(
                                                color: Colors.white70,
                                                fontSize: 9.5,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                );
              },
            ),
        ),

        // 底部固定栏：普通模式显示「引用库」；多选模式显示批量操作
        SafeArea(
          top: false,
          child: AnimatedSize(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            alignment: Alignment.bottomCenter,
            child: Container(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              decoration: BoxDecoration(
                color: theme.cardColor,
                border: Border(top: BorderSide(color: theme.dividerColor)),
              ),
              child: _managingDetailAssets
                  ? _buildDetailMultiSelectBar(context, visibleItems)
                  : _buildDetailNormalBar(theme, lib, pinnedItems),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildDetailNormalBar(
    ThemeData theme,
    AssetLibrary lib,
    List<ReferenceAssetItem> pinnedItems,
  ) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (lib.autoSaveGenerated)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(Icons.auto_mode_rounded, size: 13),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    '已开启自动存入：引用本库生成的成图将自动归档到此库',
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
        SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            onPressed: pinnedItems.isEmpty ? null : () => _mountLibrary(lib),
            icon: const Icon(Icons.auto_awesome_motion_rounded, size: 17),
            label: Text(
              pinnedItems.isEmpty
                  ? '点击右上角「多选」设为参考资产后即可引用'
                  : '引用「${lib.name}」（附带已选 ${pinnedItems.length} 张参考图）',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildDetailMultiSelectBar(
    BuildContext context,
    List<ReferenceAssetItem> visibleItems,
  ) {
    final theme = Theme.of(context);
    final selectedIds = _managedAssetIds;
    final selectedCount = selectedIds.length;
    final canAct = selectedCount > 0 && !_deletingFromCloud;
    final selectedItems =
        visibleItems.where((a) => selectedIds.contains(a.id)).toList();
    final allPinned = selectedItems.isNotEmpty &&
        selectedItems.every((a) => a.selectedAsReference);
    final selectedAssetIds = selectedIds.toList();
    final referenceLabel = allPinned
        ? (selectedCount > 0 ? '取消参考 ($selectedCount)' : '取消参考')
        : (selectedCount > 0 ? '设为参考资产 ($selectedCount)' : '设为参考资产');

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: double.infinity,
          child: FilledButton.tonalIcon(
            onPressed: canAct
                ? () => _applyReferenceSelection(visibleItems, !allPinned)
                : null,
            icon: Icon(
              allPinned
                  ? Icons.bookmark_remove_outlined
                  : Icons.bookmark_add_outlined,
              size: 17,
            ),
            label: Text(
              referenceLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: canAct
                    ? () => _confirmAndMoveSelectedToTrash(selectedAssetIds)
                    : null,
                icon: const Icon(Icons.delete_outline_rounded, size: 17),
                label: Text(
                  selectedCount > 0 ? '移入回收站 ($selectedCount)' : '移入回收站',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: theme.colorScheme.error,
                  foregroundColor: theme.colorScheme.onError,
                ),
                onPressed: canAct
                    ? () {
                        final hasLinked = selectedItems.any((a) =>
                            ImageStore.isLinkedFileId(a.imageId));
                        _confirmAndDeleteFromCloud(
                          assetIds: selectedAssetIds,
                          hasLinkedFiles: hasLinked,
                        );
                      }
                    : null,
                icon: _deletingFromCloud
                    ? SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: theme.colorScheme.onError,
                        ),
                      )
                    : const Icon(Icons.cloud_off_rounded, size: 17),
                label: Text(
                  _deletingFromCloud
                      ? '正在删除…'
                      : (selectedCount > 0
                          ? '从云端删除 ($selectedCount)'
                          : '从云端删除'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          selectedCount == 0
              ? '点击图片勾选后，可批量设为参考、移入回收站或从云端删除'
              : '从云端删除将移除云端文件，并同步删除所有已同步设备上的选中资产',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  Future<void> _showAssetContextMenu(ReferenceAssetItem asset) async {
    await showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.add_photo_alternate_outlined),
              title: const Text('仅挂载此单张到输入框'),
              onTap: () async {
                Navigator.of(ctx).pop();
                final draft = await ref
                    .read(referenceAssetsProvider.notifier)
                    .toInputDraft(asset);
                if (draft != null && mounted) {
                  ref.read(composerProvider.notifier).addInputImage(draft);
                  AppToast.success(context, '已挂载「${asset.name}」');
                }
              },
            ),
            ListTile(
              leading: Icon(
                asset.selectedAsReference
                    ? Icons.check_box_outlined
                    : Icons.check_box_outline_blank_rounded,
              ),
              title: Text(asset.selectedAsReference ? '取消勾选为参考资产' : '勾选为参考资产'),
              onTap: () {
                Navigator.of(ctx).pop();
                ref
                    .read(referenceAssetsProvider.notifier)
                    .toggleSelectedAsReference(asset.id);
              },
            ),
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('编辑名称、角色与备注'),
              onTap: () {
                Navigator.of(ctx).pop();
                _editSingleAsset(asset);
              },
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline_rounded),
              title: const Text('移入回收站（可找回）'),
              onTap: () async {
                Navigator.of(ctx).pop();
                final ok = await ConfirmDialog.show(
                  context,
                  title: '移入回收站',
                  content: '确定将「${asset.name}」移入回收站吗？\n可在资产库右上角「回收站」中随时恢复。',
                  confirmLabel: '移入回收站',
                  destructive: true,
                );
                if (ok && mounted) {
                  await ref
                      .read(referenceAssetsProvider.notifier)
                      .deleteAsset(asset.id, moveToTrash: true);
                  if (mounted) {
                    AppToast.success(context, '已移入回收站，可在回收站中找回');
                  }
                }
              },
            ),
            ListTile(
              leading: Icon(
                Icons.cloud_off_rounded,
                color: Theme.of(ctx).colorScheme.error,
              ),
              title: Text(
                '从云端删除（同步删除所有设备）',
                style: TextStyle(color: Theme.of(ctx).colorScheme.error),
              ),
              onTap: () {
                Navigator.of(ctx).pop();
                _confirmAndDeleteFromCloud(
                  assetIds: [asset.id],
                  hasLinkedFiles: ImageStore.isLinkedFileId(asset.imageId),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showTrashItemContextMenu(TrashedAssetItem entry) async {
    await showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.restore_rounded),
              title: Text('恢复到「${entry.originalLibraryName}」'),
              onTap: () async {
                Navigator.of(ctx).pop();
                final restored = await ref
                    .read(referenceAssetsProvider.notifier)
                    .restoreFromTrash([entry.id]);
                if (mounted && restored > 0) {
                  setState(() => _selectedTrashIds.remove(entry.id));
                  AppToast.success(
                    context,
                    '已恢复到「${entry.originalLibraryName}」',
                  );
                }
              },
            ),
            ListTile(
              leading: Icon(
                Icons.delete_forever_outlined,
                color: Theme.of(ctx).colorScheme.error,
              ),
              title: Text(
                '彻底删除（仅清理本机）',
                style: TextStyle(color: Theme.of(ctx).colorScheme.error),
              ),
              onTap: () async {
                Navigator.of(ctx).pop();
                final ok = await ConfirmDialog.show(
                  context,
                  title: '彻底删除资产',
                  content: '确定彻底删除「${entry.item.name}」吗？删除后将无法再从回收站找回。',
                  confirmLabel: '彻底删除',
                  destructive: true,
                );
                if (ok && mounted) {
                  await ref
                      .read(referenceAssetsProvider.notifier)
                      .permanentlyDeleteFromTrash([entry.id]);
                  if (mounted) {
                    setState(() => _selectedTrashIds.remove(entry.id));
                    AppToast.success(context, '已彻底删除');
                  }
                }
              },
            ),
            ListTile(
              leading: Icon(
                Icons.cloud_off_rounded,
                color: Theme.of(ctx).colorScheme.error,
              ),
              title: Text(
                '从云端删除（同步删除所有设备）',
                style: TextStyle(color: Theme.of(ctx).colorScheme.error),
              ),
              onTap: () {
                Navigator.of(ctx).pop();
                _confirmAndDeleteFromCloud(
                  trashIds: [entry.id],
                  hasLinkedFiles: ImageStore.isLinkedFileId(entry.item.imageId),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTrashView(BuildContext context, ReferenceAssetsState state) {
    final theme = Theme.of(context);
    final trash = state.trash;
    final validSelected = _selectedTrashIds
        .where((id) => trash.any((t) => t.id == id))
        .toList();

    return Column(
      children: [
        Center(
          child: Container(
            width: 38,
            height: 4,
            margin: const EdgeInsets.only(top: 10, bottom: 6),
            decoration: BoxDecoration(
              color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.35),
              borderRadius: BorderRadius.circular(4),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 12, 6),
          child: Row(
            children: [
              IconButton(
                tooltip: '返回资料库列表',
                icon: const Icon(Icons.arrow_back_rounded),
                onPressed: _closeTrashView,
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '回收站',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    Text(
                      trash.isEmpty
                          ? '误删的资产会暂存于此，方便随时找回'
                          : '共 ${trash.length} 张 · 仅本机保留，可恢复或同步删除云端',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              if (trash.isNotEmpty) ...[
                TextButton(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                  ),
                  onPressed: _deletingFromCloud
                      ? null
                      : () async {
                          final ok = await ConfirmDialog.show(
                            context,
                            title: '全部恢复',
                            content:
                                '确定将回收站内的全部 ${trash.length} 张资产恢复回各自原资产库吗？（若原库已删将自动按原名重建）',
                            confirmLabel: '全部恢复',
                          );
                          if (ok && mounted) {
                            final count = await ref
                                .read(referenceAssetsProvider.notifier)
                                .restoreAllTrash();
                            if (context.mounted) {
                              setState(() => _selectedTrashIds.clear());
                              AppToast.success(context, '已恢复 $count 张资产');
                            }
                          }
                        },
                  child: const Text('全部恢复', style: TextStyle(fontSize: 12)),
                ),
                TextButton(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    foregroundColor: theme.colorScheme.error,
                  ),
                  onPressed: _deletingFromCloud
                      ? null
                      : () async {
                          final ok = await ConfirmDialog.show(
                            context,
                            title: '清空回收站',
                            content:
                                '确定彻底清空回收站内的全部 ${trash.length} 张本机记录吗？清空后无法再找回（不会删除任务历史图片或电脑原文件）。',
                            confirmLabel: '清空',
                            destructive: true,
                          );
                          if (ok && mounted) {
                            final count = await ref
                                .read(referenceAssetsProvider.notifier)
                                .emptyTrash();
                            if (context.mounted) {
                              setState(() => _selectedTrashIds.clear());
                              AppToast.success(context, '已清空回收站 ($count 张)');
                            }
                          }
                        },
                  child: const Text('清空', style: TextStyle(fontSize: 12)),
                ),
              ],
            ],
          ),
        ),
        if (trash.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 12, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    validSelected.isEmpty
                        ? '点击图片勾选要恢复或删除的资产'
                        : '已选 ${validSelected.length} / ${trash.length} 张',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontWeight: validSelected.isNotEmpty
                          ? FontWeight.w700
                          : FontWeight.normal,
                    ),
                  ),
                ),
                TextButton(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  onPressed: () {
                    setState(() {
                      if (validSelected.length == trash.length) {
                        _selectedTrashIds.clear();
                      } else {
                        _selectedTrashIds
                          ..clear()
                          ..addAll(trash.map((t) => t.id));
                      }
                    });
                  },
                  child: Text(
                    validSelected.length == trash.length ? '取消全选' : '全选',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ],
            ),
          ),
        Expanded(
          child: trash.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.delete_outline_rounded,
                          size: 42,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                        const SizedBox(height: 10),
                        Text('回收站为空', style: theme.textTheme.titleSmall),
                        const SizedBox(height: 6),
                        Text(
                          '误删的资产或资料库内图片会暂存在这里，支持随时一键找回恢复，或选择彻底清理 / 从云端同步删除。',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                            height: 1.45,
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              : LayoutBuilder(
                  builder: (context, constraints) {
                    final cols = constraints.maxWidth >= 780
                        ? 5
                        : (constraints.maxWidth >= 520 ? 4 : 3);
                    return GridView.builder(
                      controller: _trashScrollCtrl,
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: cols,
                        crossAxisSpacing: 8,
                        mainAxisSpacing: 8,
                        childAspectRatio: 0.84,
                      ),
                      itemCount: trash.length,
                      itemBuilder: (_, idx) {
                        final entry = trash[idx];
                        final selected = _selectedTrashIds.contains(entry.id);
                        return RepaintBoundary(
                          child: GestureDetector(
                            onTap: () {
                              setState(() {
                                if (selected) {
                                  _selectedTrashIds.remove(entry.id);
                                } else {
                                  _selectedTrashIds.add(entry.id);
                                }
                              });
                            },
                            onLongPress: () =>
                                _showTrashItemContextMenu(entry),
                            onSecondaryTap: () =>
                                _showTrashItemContextMenu(entry),
                            child: Container(
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: selected
                                      ? theme.colorScheme.primary
                                      : theme.dividerColor,
                                  width: selected ? 2.2 : 1,
                                ),
                              ),
                              clipBehavior: Clip.antiAlias,
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  StoredImageView(
                                    imageId: entry.item.imageId,
                                    fit: BoxFit.cover,
                                    memCacheWidth: 260,
                                  ),
                                  Positioned(
                                    top: 5,
                                    right: 5,
                                    child: Container(
                                      width: 22,
                                      height: 22,
                                      decoration: BoxDecoration(
                                        color: selected
                                            ? theme.colorScheme.primary
                                            : Colors.black
                                                .withValues(alpha: 0.55),
                                        shape: BoxShape.circle,
                                        border: Border.all(
                                          color: Colors.white,
                                          width: 1.5,
                                        ),
                                      ),
                                      child: selected
                                          ? Icon(
                                              Icons.check_rounded,
                                              size: 14,
                                              color:
                                                  theme.colorScheme.onPrimary,
                                            )
                                          : null,
                                    ),
                                  ),
                                  Positioned(
                                    left: 0,
                                    right: 0,
                                    bottom: 0,
                                    child: Container(
                                      padding: const EdgeInsets.fromLTRB(
                                          6, 12, 6, 5),
                                      decoration: BoxDecoration(
                                        gradient: LinearGradient(
                                          begin: Alignment.topCenter,
                                          end: Alignment.bottomCenter,
                                          colors: [
                                            Colors.transparent,
                                            Colors.black
                                                .withValues(alpha: 0.82),
                                          ],
                                        ),
                                      ),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Text(
                                            entry.originalLibraryName,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 10,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                          Text(
                                            _formatRelativeDeleteTime(
                                                entry.deletedAt),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              color: Colors.white70,
                                              fontSize: 9,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    );
                  },
                ),
        ),
        if (trash.isNotEmpty)
          SafeArea(
            top: false,
            child: Container(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
              decoration: BoxDecoration(
                color: theme.cardColor,
                border: Border(top: BorderSide(color: theme.dividerColor)),
              ),
              child: validSelected.isEmpty
                  ? Center(
                      child: Text(
                        '点击上方图片勾选后可批量恢复、彻底删除或从云端删除',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    )
                  : Row(
                      children: [
                        Expanded(
                          child: FilledButton.icon(
                            style: FilledButton.styleFrom(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 8),
                            ),
                            onPressed: _deletingFromCloud
                                ? null
                                : () async {
                                    final count = await ref
                                        .read(referenceAssetsProvider.notifier)
                                        .restoreFromTrash(validSelected);
                                    if (context.mounted) {
                                      setState(() => _selectedTrashIds
                                          .removeAll(validSelected));
                                      AppToast.success(
                                        context,
                                        '已恢复 $count 张资产',
                                      );
                                    }
                                  },
                            icon: const Icon(Icons.restore_rounded, size: 16),
                            label: Text(
                              '恢复 (${validSelected.length})',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: OutlinedButton(
                            style: OutlinedButton.styleFrom(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 8),
                              foregroundColor: theme.colorScheme.error,
                            ),
                            onPressed: _deletingFromCloud
                                ? null
                                : () async {
                                    final ok = await ConfirmDialog.show(
                                      context,
                                      title: '彻底删除资产',
                                      content:
                                          '确定彻底删除选中的 ${validSelected.length} 张回收站记录吗？删除后将无法再找回。',
                                      confirmLabel: '彻底删除',
                                      destructive: true,
                                    );
                                    if (ok && mounted) {
                                      final count = await ref
                                          .read(
                                              referenceAssetsProvider.notifier)
                                          .permanentlyDeleteFromTrash(
                                              validSelected);
                                      if (context.mounted) {
                                        setState(() => _selectedTrashIds
                                            .removeAll(validSelected));
                                        AppToast.success(
                                            context, '已彻底删除 $count 张资产');
                                      }
                                    }
                                  },
                            child: const Text(
                              '彻底删除',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: FilledButton(
                            style: FilledButton.styleFrom(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 8),
                              backgroundColor: theme.colorScheme.error,
                              foregroundColor: theme.colorScheme.onError,
                            ),
                            onPressed: _deletingFromCloud
                                ? null
                                : () {
                                    final hasLinked = trash.any((t) =>
                                        validSelected.contains(t.id) &&
                                        ImageStore.isLinkedFileId(
                                            t.item.imageId));
                                    _confirmAndDeleteFromCloud(
                                      trashIds: validSelected,
                                      hasLinkedFiles: hasLinked,
                                    );
                                  },
                            child: Text(
                              _deletingFromCloud ? '删除中…' : '删云端',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ],
                    ),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final state = ref.watch(referenceAssetsProvider);
    final composerDrafts = _tab == 1
        ? ref.watch(composerProvider.select((c) => c.inputImages))
        : const <InputImageDraft>[];
    final openedLib =
        _openedLibraryId != null ? state.libraryById(_openedLibraryId!) : null;

    final filteredLibs = state.libraries.where((lib) {
      if (_search.trim().isEmpty) return true;
      final q = _search.trim().toLowerCase();
      return lib.name.toLowerCase().contains(q) ||
          lib.defaultRole.labelZh.toLowerCase().contains(q) ||
          (lib.roleNote ?? '').toLowerCase().contains(q);
    }).toList();

    final listBody = Column(
      children: [
        Center(
          child: Container(
            width: 38,
            height: 4,
            margin: const EdgeInsets.only(top: 10, bottom: 8),
            decoration: BoxDecoration(
              color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.35),
              borderRadius: BorderRadius.circular(4),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '角色与风格资产库',
                      style: theme.textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    Text(
                      GallerySaverService.isDesktop
                          ? '直接引用本地文件夹 · 零复制同步 · 精选参考图子集'
                          : '按相册自动分库 · 精选参考图子集 · 命中图床缓存免重复上传',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              if (_importing)
                const Padding(
                  padding: EdgeInsets.only(right: 8),
                  child: SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              if (state.libraries.any((l) => l.isLinkedFolder))
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: IconButton.filledTonal(
                    visualDensity: VisualDensity.compact,
                    tooltip: '同步全部直连文件夹',
                    onPressed: _importing ? null : _syncAllLinkedLibraries,
                    icon: const Icon(Icons.sync_rounded, size: 18),
                  ),
                ),
              FilledButton.tonalIcon(
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
                onPressed: _importing ? null : _openAlbumMultiImportDialog,
                icon: Icon(
                  GallerySaverService.isDesktop
                      ? Icons.folder_open_rounded
                      : Icons.photo_album_outlined,
                  size: 16,
                ),
                label: Text(
                  GallerySaverService.isDesktop ? '批量导入' : '导入相册',
                  maxLines: 1,
                  softWrap: false,
                ),
              ),
              const SizedBox(width: 6),
              IconButton.filledTonal(
                visualDensity: VisualDensity.compact,
                tooltip: state.trash.isEmpty
                    ? '回收站'
                    : '回收站 (${state.trash.length})',
                onPressed: _openTrashView,
                icon: Badge.count(
                  isLabelVisible: state.trash.isNotEmpty,
                  count: state.trash.length,
                  child: const Icon(Icons.delete_outline_rounded, size: 18),
                ),
              ),
              const SizedBox(width: 6),
              IconButton.filledTonal(
                visualDensity: VisualDensity.compact,
                tooltip: _tab == 0 ? '新建资产库' : '新建组合套组',
                onPressed: () => _tab == 0
                    ? _showLibrarySettingsDialog()
                    : _createOrEditPack(),
                icon: const Icon(Icons.add_rounded, size: 18),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),

        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              Expanded(
                child: ChoiceChip(
                  label: Center(
                    child: Text('角色/风格库 (${state.libraries.length})'),
                  ),
                  selected: _tab == 0,
                  onSelected: (_) => setState(() => _tab = 0),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: ChoiceChip(
                  label: Center(
                    child: Text('跨库套组 (${state.packs.length})'),
                  ),
                  selected: _tab == 1,
                  onSelected: (_) => setState(() => _tab = 1),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),

        if (_tab == 0) ...[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    onChanged: (v) => setState(() => _search = v),
                    decoration: const InputDecoration(
                      isDense: true,
                      prefixIcon: Icon(Icons.search_rounded, size: 18),
                      hintText: '搜索角色名、相册名或画风标签…',
                    ),
                  ),
                ),
                if (state.libraries.length >= 2) ...[
                  const SizedBox(width: 8),
                  FilledButton.tonalIcon(
                    key: const ValueKey('merge-libraries-btn'),
                    style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      minimumSize: const Size(0, 40),
                    ),
                    onPressed: _importing ? null : () => _showMergeLibrariesDialog(),
                    icon: const Icon(Icons.merge_rounded, size: 17),
                    label: const Text(
                      '合并库',
                      maxLines: 1,
                      softWrap: false,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: filteredLibs.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.collections_bookmark_outlined,
                            size: 42,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                          const SizedBox(height: 10),
                          Text(
                            state.libraries.isEmpty
                                ? '还没有角色 / 风格资产库'
                                : '没有匹配的资产库',
                            style: theme.textTheme.titleSmall,
                          ),
                          const SizedBox(height: 6),
                          Text(
                            GallerySaverService.isDesktop
                                ? '点击右上角「批量导入」可按住 Ctrl / Shift 一次多选多个文件夹（或选父目录自动识别子文件夹），并支持继续追加跨目录批量建库。'
                                : '点击右上角「导入相册」可一次勾选整册或多个相册自动按相册名建库；也可直接从系统相册通过分享按钮批量导入。',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                              height: 1.45,
                            ),
                          ),
                          const SizedBox(height: 14),
                          FilledButton.icon(
                            onPressed:
                                _importing ? null : _openAlbumMultiImportDialog,
                            icon: Icon(
                              GallerySaverService.isDesktop
                                  ? Icons.folder_open_rounded
                                  : Icons.photo_album_outlined,
                              size: 17,
                            ),
                            label: Text(
                              GallerySaverService.isDesktop
                                  ? '从本地文件夹批量导入'
                                  : '整册导入本机相册',
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                : LayoutBuilder(
                    builder: (context, constraints) {
                      final cols = constraints.maxWidth >= 780
                          ? 4
                          : (constraints.maxWidth >= 520 ? 3 : 2);
                      return GridView.builder(
                        controller: _librariesScrollCtrl,
                        scrollCacheExtent: const ScrollCacheExtent.pixels(720),
                        addAutomaticKeepAlives: false,
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: cols,
                          crossAxisSpacing: 10,
                          mainAxisSpacing: 10,
                          childAspectRatio: 0.74,
                        ),
                        itemCount: filteredLibs.length,
                        itemBuilder: (_, idx) {
                      final lib = filteredLibs[idx];
                      final all = state.assetsInLibrary(lib.id);
                      final pinned = state.selectedReferencesInLibrary(lib.id);
                      final coverIds = state.coverImageIdsForLibrary(lib.id);

                      return RepaintBoundary(
                        child: Card(
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                          onTap: () => _openLibraryDetail(lib.id),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Expanded(
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    _LibraryCoverMosaic(imageIds: coverIds),
                                    Positioned(
                                      top: 6,
                                      left: 6,
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 6, vertical: 2),
                                        decoration: BoxDecoration(
                                          color: Colors.black
                                              .withValues(alpha: 0.78),
                                          borderRadius:
                                              BorderRadius.circular(6),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(lib.defaultRole.icon,
                                                size: 11, color: Colors.white),
                                            const SizedBox(width: 3),
                                            Text(
                                              lib.defaultRole.shortLabelZh,
                                              style: const TextStyle(
                                                color: Colors.white,
                                                fontSize: 10,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                    if (lib.isLinkedFolder ||
                                        lib.autoSaveGenerated ||
                                        (!GallerySaverService.isDesktop &&
                                            lib.syncToAlbum))
                                      Positioned(
                                        top: 6,
                                        right: 6,
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            if (lib.isLinkedFolder)
                                              Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                        horizontal: 5,
                                                        vertical: 2),
                                                margin: EdgeInsets.only(
                                                  right: lib.autoSaveGenerated
                                                      ? 3
                                                      : 0,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: const Color(0xFF10B981)
                                                      .withValues(alpha: 0.88),
                                                  borderRadius:
                                                      BorderRadius.circular(6),
                                                ),
                                                child: const Row(
                                                  mainAxisSize:
                                                      MainAxisSize.min,
                                                  children: [
                                                    Icon(Icons.link_rounded,
                                                        size: 10,
                                                        color: Colors.white),
                                                    SizedBox(width: 2),
                                                    Text(
                                                      '直连',
                                                      style: TextStyle(
                                                        color: Colors.white,
                                                        fontSize: 9.5,
                                                        fontWeight:
                                                            FontWeight.w600,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            if (!GallerySaverService.isDesktop &&
                                                lib.syncToAlbum)
                                              Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                        horizontal: 5,
                                                        vertical: 2),
                                                margin: EdgeInsets.only(
                                                  right: lib.autoSaveGenerated
                                                      ? 3
                                                      : 0,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: const Color(0xFF2563EB)
                                                      .withValues(alpha: 0.88),
                                                  borderRadius:
                                                      BorderRadius.circular(6),
                                                ),
                                                child: const Icon(
                                                  Icons.sync_rounded,
                                                  size: 11,
                                                  color: Colors.white,
                                                ),
                                              ),
                                            if (lib.autoSaveGenerated)
                                              Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                        horizontal: 5,
                                                        vertical: 2),
                                                decoration: BoxDecoration(
                                                  color: Colors.black
                                                      .withValues(alpha: 0.8),
                                                  borderRadius:
                                                      BorderRadius.circular(6),
                                                ),
                                                child: const Row(
                                                  mainAxisSize: MainAxisSize.min,
                                                  children: [
                                                    Icon(Icons.auto_mode_rounded,
                                                        size: 10,
                                                        color: Colors.white),
                                                    SizedBox(width: 2),
                                                    Text(
                                                      '自动存',
                                                      style: TextStyle(
                                                        color: Colors.white,
                                                        fontSize: 9.5,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                          ],
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                              Padding(
                                padding: const EdgeInsets.fromLTRB(8, 8, 8, 6),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      lib.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w700,
                                        height: 1.3,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      '${all.length} 张 · 参考 ${pinned.length} 张',
                                      style:
                                          theme.textTheme.labelSmall?.copyWith(
                                        color:
                                            theme.colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                                    const SizedBox(height: 6),
                                    Row(
                                      children: [
                                        Expanded(
                                          child: FilledButton(
                                            style: FilledButton.styleFrom(
                                              visualDensity:
                                                  VisualDensity.compact,
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                      horizontal: 6),
                                              minimumSize: const Size(0, 30),
                                            ),
                                            onPressed: () => _mountLibrary(lib),
                                            child: const Text(
                                              '引用',
                                              maxLines: 1,
                                              softWrap: false,
                                              style: TextStyle(fontSize: 12),
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 4),
                                        IconButton(
                                          visualDensity: VisualDensity.compact,
                                          padding: EdgeInsets.zero,
                                          constraints: const BoxConstraints(
                                            minWidth: 30,
                                            minHeight: 30,
                                          ),
                                          tooltip: '库设置',
                                          icon: const Icon(
                                            Icons.settings_outlined,
                                            size: 17,
                                          ),
                                          onPressed: () =>
                                              _showLibrarySettingsDialog(
                                                  existing: lib),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                        ),
                      );
                    },
                  );
                },
              ),
          ),
        ] else ...[
          if (composerDrafts.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: OutlinedButton.icon(
                onPressed: () async {
                  final saved = await ReferenceAssetsSheet
                      .showSavePackFromDraftsDialog(
                    context,
                    ref,
                    composerDrafts,
                  );
                  if (saved != null && context.mounted) {
                    AppToast.success(context, '已将当前参考图存为套组「${saved.name}」');
                  }
                },
                icon: const Icon(Icons.bookmark_add_outlined, size: 17),
                label: Text(
                  '将当前输入框的 ${composerDrafts.length} 张参考图存为套组',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          Expanded(
            child: state.packs.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        '还没有跨库组合套组。\n你可以把多个不同库里的「主角 + 画风 + 场景」编排成一套情绪板，一键挂载。',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                          height: 1.5,
                        ),
                      ),
                    ),
                  )
                : ListView.separated(
                    controller: widget.scrollController,
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                    itemCount: state.packs.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 10),
                    itemBuilder: (_, idx) {
                      final pack = state.packs[idx];
                      final packAssets = pack.assetIds
                          .map(state.assetById)
                          .whereType<ReferenceAssetItem>()
                          .toList();
                      return Card(
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      pack.name,
                                      style: theme.textTheme.titleSmall
                                          ?.copyWith(
                                              fontWeight: FontWeight.w700),
                                    ),
                                  ),
                                  IconButton(
                                    visualDensity: VisualDensity.compact,
                                    icon: const Icon(Icons.edit_outlined,
                                        size: 18),
                                    onPressed: () =>
                                        _createOrEditPack(existing: pack),
                                  ),
                                  IconButton(
                                    visualDensity: VisualDensity.compact,
                                    icon: Icon(
                                      Icons.delete_outline_rounded,
                                      size: 18,
                                      color: theme.colorScheme.error,
                                    ),
                                    onPressed: () async {
                                      final ok = await ConfirmDialog.show(
                                        context,
                                        title: '删除套组',
                                        content:
                                            '确定删除套组「${pack.name}」吗？',
                                        confirmLabel: '删除',
                                        destructive: true,
                                      );
                                      if (ok && context.mounted) {
                                        await ref
                                            .read(referenceAssetsProvider
                                                .notifier)
                                            .deletePack(pack.id);
                                        if (context.mounted) {
                                          AppToast.success(context, '已删除套组');
                                        }
                                      }
                                    },
                                  ),
                                ],
                              ),
                              if (packAssets.isNotEmpty) ...[
                                const SizedBox(height: 8),
                                SizedBox(
                                  height: 54,
                                  child: ListView.separated(
                                    scrollDirection: Axis.horizontal,
                                    itemCount: packAssets.length,
                                    separatorBuilder: (_, _) =>
                                        const SizedBox(width: 6),
                                    itemBuilder: (_, i) {
                                      final a = packAssets[i];
                                      return ClipRRect(
                                        borderRadius: BorderRadius.circular(8),
                                        child: SizedBox(
                                          width: 54,
                                          height: 54,
                                          child: StoredImageView(
                                            imageId: a.imageId,
                                            fit: BoxFit.cover,
                                            memCacheWidth: 140,
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                                ),
                              ],
                              const SizedBox(height: 10),
                              SizedBox(
                                width: double.infinity,
                                child: FilledButton.icon(
                                  onPressed: packAssets.isEmpty
                                      ? null
                                      : () async {
                                          final count = await ref
                                              .read(referenceAssetsProvider
                                                  .notifier)
                                              .mountPackToComposer(pack);
                                          if (context.mounted) {
                                            AppToast.success(
                                              context,
                                              '已挂载套组「${pack.name}」($count 张)',
                                            );
                                            Navigator.of(context).pop();
                                          }
                                        },
                                  icon: const Icon(
                                      Icons.auto_awesome_motion_rounded,
                                      size: 16),
                                  label: Text(
                                    '一键挂载全部 (${packAssets.length} 张)',
                                    maxLines: 1,
                                    softWrap: false,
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
      ],
    );

    final activeIndex = _showingTrash ? 2 : (openedLib != null ? 1 : 0);

    return PopScope(
      canPop:
          openedLib == null && !_showingTrash && !_managingDetailAssets,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_managingDetailAssets) {
          _exitDetailManagementMode();
        } else if (_showingTrash) {
          _closeTrashView();
        } else if (openedLib != null) {
          _closeLibraryDetail();
        }
      },
      child: IndexedStack(
        index: activeIndex,
        children: [
          listBody,
          if (openedLib != null)
            _buildLibraryDetail(context, state, openedLib)
          else
            const SizedBox.shrink(),
          if (_showingTrash)
            _buildTrashView(context, state)
          else
            const SizedBox.shrink(),
        ],
      ),
    );
  }
}

/// 3×2 等宽满排角色选择网格：填满整行无右侧留白，选中态高对比度且图标清晰可见
class _RoleSelectorGrid extends StatelessWidget {
  final ReferenceImageRole selected;
  final ValueChanged<ReferenceImageRole> onSelected;

  const _RoleSelectorGrid({
    required this.selected,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final roles = ReferenceImageRole.values;
    final rows = [
      roles.sublist(0, 3),
      roles.sublist(3, 6),
    ];

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var rIdx = 0; rIdx < rows.length; rIdx++) ...[
          if (rIdx > 0) const SizedBox(height: 8),
          Row(
            children: [
              for (var cIdx = 0; cIdx < rows[rIdx].length; cIdx++) ...[
                if (cIdx > 0) const SizedBox(width: 8),
                Expanded(
                  child: () {
                    final role = rows[rIdx][cIdx];
                    final isSelected = role == selected;
                    final bg = isSelected
                        ? theme.colorScheme.primary
                        : theme.colorScheme.surfaceContainerHighest;
                    final fg = isSelected
                        ? theme.colorScheme.onPrimary
                        : theme.colorScheme.onSurface;
                    return Material(
                      color: bg,
                      borderRadius: BorderRadius.circular(10),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: () => onSelected(role),
                        child: Container(
                          height: 38,
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: isSelected
                                  ? theme.colorScheme.primary
                                  : theme.dividerColor,
                            ),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(role.icon, size: 15, color: fg),
                              const SizedBox(width: 5),
                              Flexible(
                                child: Text(
                                  role.shortLabelZh,
                                  maxLines: 1,
                                  softWrap: false,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: fg,
                                    fontSize: 12.5,
                                    fontWeight: isSelected
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  }(),
                ),
              ],
            ],
          ),
        ],
      ],
    );
  }
}

class _LibraryCoverMosaic extends StatelessWidget {
  final List<String> imageIds;

  const _LibraryCoverMosaic({required this.imageIds});

  @override
  Widget build(BuildContext context) {
    final bg = Theme.of(context).colorScheme.surfaceContainerHighest;
    if (imageIds.isEmpty) {
      return Container(
        color: bg,
        child: Icon(
          Icons.photo_library_outlined,
          size: 32,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      );
    }
    if (imageIds.length == 1) {
      return StoredImageView(
        imageId: imageIds.first,
        fit: BoxFit.cover,
        memCacheWidth: 320,
      );
    }
    if (imageIds.length == 2) {
      return Row(
        children: [
          Expanded(
            child: StoredImageView(
              imageId: imageIds[0],
              fit: BoxFit.cover,
              memCacheWidth: 180,
            ),
          ),
          const SizedBox(width: 1.5),
          Expanded(
            child: StoredImageView(
              imageId: imageIds[1],
              fit: BoxFit.cover,
              memCacheWidth: 180,
            ),
          ),
        ],
      );
    }
    return Column(
      children: [
        Expanded(
          child: Row(
            children: [
              Expanded(
                child: StoredImageView(
                  imageId: imageIds[0],
                  fit: BoxFit.cover,
                  memCacheWidth: 180,
                ),
              ),
              const SizedBox(width: 1.5),
              Expanded(
                child: StoredImageView(
                  imageId: imageIds[1],
                  fit: BoxFit.cover,
                  memCacheWidth: 180,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 1.5),
        Expanded(
          child: Row(
            children: [
              Expanded(
                child: StoredImageView(
                  imageId: imageIds[2],
                  fit: BoxFit.cover,
                  memCacheWidth: 180,
                ),
              ),
              if (imageIds.length >= 4) ...[
                const SizedBox(width: 1.5),
                Expanded(
                  child: StoredImageView(
                    imageId: imageIds[3],
                    fit: BoxFit.cover,
                    memCacheWidth: 180,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// 去重合并两个参考库的交互弹窗：支持搜索选库、一键互换来源/目标、实时内容去重预览与可选是否删除来源库
class _MergeLibrariesDialog extends ConsumerStatefulWidget {
  final String? initialSourceLibraryId;
  final String? initialTargetLibraryId;

  const _MergeLibrariesDialog({
    this.initialSourceLibraryId,
    this.initialTargetLibraryId,
  });

  @override
  ConsumerState<_MergeLibrariesDialog> createState() =>
      _MergeLibrariesDialogState();
}

class _MergeLibrariesDialogState extends ConsumerState<_MergeLibrariesDialog> {
  String? _sourceId;
  String? _targetId;
  bool _deleteSourceLibrary = true;
  LibraryMergePreview? _preview;
  bool _loadingPreview = false;
  bool _merging = false;
  int _previewSeq = 0;

  @override
  void initState() {
    super.initState();
    final libs = ref.read(referenceAssetsProvider).libraries;
    _sourceId = widget.initialSourceLibraryId;
    _targetId = widget.initialTargetLibraryId;
    if (_sourceId != null && _targetId == null && libs.length == 2) {
      final other = libs.where((l) => l.id != _sourceId).firstOrNull;
      _targetId = other?.id;
    } else if (_sourceId == null && _targetId == null && libs.length == 2) {
      _sourceId = libs[1].id;
      _targetId = libs[0].id;
    }
    if (_sourceId != null && _targetId != null && _sourceId != _targetId) {
      Future.microtask(_refreshPreview);
    }
  }

  Future<void> _refreshPreview() async {
    final sId = _sourceId;
    final tId = _targetId;
    if (sId == null || tId == null || sId == tId) {
      if (mounted) {
        setState(() {
          _preview = null;
          _loadingPreview = false;
        });
      }
      return;
    }
    final seq = ++_previewSeq;
    setState(() => _loadingPreview = true);
    try {
      final result = await ref
          .read(referenceAssetsProvider.notifier)
          .previewMergeLibraries(
            sourceLibraryId: sId,
            targetLibraryId: tId,
          );
      if (mounted && seq == _previewSeq) {
        setState(() {
          _preview = result;
          _loadingPreview = false;
        });
      }
    } catch (_) {
      if (mounted && seq == _previewSeq) {
        setState(() {
          _preview = null;
          _loadingPreview = false;
        });
      }
    }
  }

  Future<void> _pickLibrary({required bool isSource}) async {
    if (_merging) return;
    final assetsState = ref.read(referenceAssetsProvider);
    final libs = assetsState.libraries;
    final currentId = isSource ? _sourceId : _targetId;
    final oppositeId = isSource ? _targetId : _sourceId;
    var query = '';

    final pickedId = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) {
          final theme = Theme.of(ctx);
          final kw = query.trim().toLowerCase();
          final filtered = kw.isEmpty
              ? libs
              : libs
                  .where((l) =>
                      l.name.toLowerCase().contains(kw) ||
                      l.defaultRole.labelZh.toLowerCase().contains(kw))
                  .toList();
          return AlertDialog(
            title: Text(isSource ? '选择来源参考库' : '选择目标参考库'),
            content: SizedBox(
              width: 360,
              height: 360,
              child: Column(
                children: [
                  if (libs.length > 5) ...[
                    TextField(
                      onChanged: (v) => setModalState(() => query = v),
                      decoration: const InputDecoration(
                        isDense: true,
                        prefixIcon: Icon(Icons.search_rounded, size: 18),
                        hintText: '搜索参考库名称…',
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  Expanded(
                    child: filtered.isEmpty
                        ? Center(
                            child: Text(
                              '没有匹配的参考库',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          )
                        : ListView.builder(
                            itemCount: filtered.length,
                            itemBuilder: (_, idx) {
                              final lib = filtered[idx];
                              final count =
                                  assetsState.assetsInLibrary(lib.id).length;
                              final pinned = assetsState
                                  .selectedReferencesInLibrary(lib.id)
                                  .length;
                              final coverIds =
                                  assetsState.coverImageIdsForLibrary(lib.id);
                              final isCurrent = lib.id == currentId;
                              final isOpposite = lib.id == oppositeId;
                              return ListTile(
                                dense: true,
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                selected: isCurrent,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                leading: ClipRRect(
                                  borderRadius: BorderRadius.circular(8),
                                  child: SizedBox(
                                    width: 40,
                                    height: 40,
                                    child: coverIds.isNotEmpty
                                        ? StoredImageView(
                                            imageId: coverIds.first,
                                            fit: BoxFit.cover,
                                            memCacheWidth: 120,
                                          )
                                        : Container(
                                            color: theme.colorScheme
                                                .surfaceContainerHighest,
                                            child: Icon(
                                              lib.defaultRole.icon,
                                              size: 18,
                                            ),
                                          ),
                                  ),
                                ),
                                title: Row(
                                  children: [
                                    Flexible(
                                      child: Text(
                                        lib.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                    if (lib.isLinkedFolder) ...[
                                      const SizedBox(width: 5),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 5,
                                          vertical: 1,
                                        ),
                                        decoration: BoxDecoration(
                                          color: const Color(0xFF10B981)
                                              .withValues(alpha: 0.16),
                                          borderRadius:
                                              BorderRadius.circular(4),
                                        ),
                                        child: const Text(
                                          '直连',
                                          style: TextStyle(
                                            color: Color(0xFF10B981),
                                            fontSize: 10,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                      ),
                                    ],
                                    if (isOpposite) ...[
                                      const SizedBox(width: 5),
                                      Text(
                                        isSource ? '(当前目标)' : '(当前来源)',
                                        style: theme.textTheme.labelSmall
                                            ?.copyWith(
                                          color: theme
                                              .colorScheme.onSurfaceVariant,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                                subtitle: Text(
                                  '$count 张 · 参考 $pinned 张 · ${lib.defaultRole.shortLabelZh}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 11.5),
                                ),
                                trailing: isCurrent
                                    ? const Icon(Icons.check_rounded, size: 18)
                                    : null,
                                onTap: () => Navigator.of(ctx).pop(lib.id),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(null),
                child: const Text('取消'),
              ),
            ],
          );
        },
      ),
    );

    if (pickedId == null || !mounted) return;
    setState(() {
      if (isSource) {
        if (pickedId == _targetId) {
          _targetId = _sourceId;
        }
        _sourceId = pickedId;
      } else {
        if (pickedId == _sourceId) {
          _sourceId = _targetId;
        }
        _targetId = pickedId;
      }
    });
    await _refreshPreview();
  }

  Future<void> _swapDirection() async {
    if (_merging || (_sourceId == null && _targetId == null)) return;
    setState(() {
      final tmp = _sourceId;
      _sourceId = _targetId;
      _targetId = tmp;
    });
    await _refreshPreview();
  }

  Future<void> _executeMerge() async {
    final sId = _sourceId;
    final tId = _targetId;
    if (sId == null || tId == null || sId == tId || _merging) return;
    setState(() => _merging = true);
    try {
      final summary =
          await ref.read(referenceAssetsProvider.notifier).mergeLibraries(
                sourceLibraryId: sId,
                targetLibraryId: tId,
                deleteSourceLibrary: _deleteSourceLibrary,
              );
      if (mounted) {
        Navigator.of(context).pop(summary);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _merging = false);
        AppToast.error(context, '合并参考库失败：$e');
      }
    }
  }

  Widget _buildLibrarySlotCard({
    required Key key,
    required ThemeData theme,
    required ReferenceAssetsState assetsState,
    required String label,
    required String placeholder,
    required AssetLibrary? library,
    required VoidCallback onTap,
  }) {
    final count = library != null ? assetsState.assetsInLibrary(library.id).length : 0;
    final pinned = library != null
        ? assetsState.selectedReferencesInLibrary(library.id).length
        : 0;
    final coverIds = library != null
        ? assetsState.coverImageIdsForLibrary(library.id)
        : const <String>[];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: theme.textTheme.labelMedium?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 6),
        Material(
          color: theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            key: key,
            borderRadius: BorderRadius.circular(12),
            onTap: _merging ? null : onTap,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: library != null
                      ? theme.colorScheme.primary.withValues(alpha: 0.45)
                      : theme.dividerColor,
                ),
              ),
              child: Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: SizedBox(
                      width: 40,
                      height: 40,
                      child: library == null
                          ? Container(
                              color: theme.colorScheme.surface,
                              child: Icon(
                                Icons.collections_bookmark_outlined,
                                size: 18,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            )
                          : (coverIds.isNotEmpty
                              ? StoredImageView(
                                  imageId: coverIds.first,
                                  fit: BoxFit.cover,
                                  memCacheWidth: 120,
                                )
                              : Container(
                                  color: theme.colorScheme.surface,
                                  child: Icon(
                                    library.defaultRole.icon,
                                    size: 18,
                                  ),
                                )),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: library == null
                        ? Text(
                            placeholder,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          )
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      library.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w700,
                                        fontSize: 13.5,
                                      ),
                                    ),
                                  ),
                                  if (library.isLinkedFolder) ...[
                                    const SizedBox(width: 5),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 5,
                                        vertical: 1,
                                      ),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFF10B981)
                                            .withValues(alpha: 0.16),
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                      child: const Text(
                                        '直连',
                                        style: TextStyle(
                                          color: Color(0xFF10B981),
                                          fontSize: 10,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '$count 张 · 参考 $pinned 张 · ${library.defaultRole.shortLabelZh}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    Icons.unfold_more_rounded,
                    size: 18,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildStatChip(ThemeData theme, String label, String value) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 7),
        decoration: BoxDecoration(
          color: theme.colorScheme.surface,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: theme.dividerColor),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 1),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                fontSize: 10.5,
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final assetsState = ref.watch(referenceAssetsProvider);
    final sourceLib = _sourceId != null ? assetsState.libraryById(_sourceId!) : null;
    final targetLib = _targetId != null ? assetsState.libraryById(_targetId!) : null;
    final canMerge = sourceLib != null &&
        targetLib != null &&
        sourceLib.id != targetLib.id &&
        !_merging;

    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.merge_rounded, size: 20),
          SizedBox(width: 8),
          Expanded(
            child: Text(
              '合并参考库',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildLibrarySlotCard(
                key: const ValueKey('merge-source-picker'),
                theme: theme,
                assetsState: assetsState,
                label: '来源库（将被合并）',
                placeholder: '点击选择来源参考库',
                library: sourceLib,
                onTap: () => _pickLibrary(isSource: true),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.arrow_downward_rounded,
                      size: 16,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      '去重合并到',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(width: 8),
                    TextButton.icon(
                      key: const ValueKey('merge-swap-btn'),
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      onPressed: (_merging ||
                              (_sourceId == null && _targetId == null))
                          ? null
                          : _swapDirection,
                      icon: const Icon(Icons.swap_vert_rounded, size: 15),
                      label: const Text('互换', style: TextStyle(fontSize: 12)),
                    ),
                  ],
                ),
              ),
              _buildLibrarySlotCard(
                key: const ValueKey('merge-target-picker'),
                theme: theme,
                assetsState: assetsState,
                label: '目标库（保留名称与设置）',
                placeholder: '点击选择目标参考库',
                library: targetLib,
                onTap: () => _pickLibrary(isSource: false),
              ),
              if (sourceLib != null &&
                  targetLib != null &&
                  sourceLib.id != targetLib.id) ...[
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: theme.dividerColor),
                  ),
                  child: _loadingPreview
                      ? Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              '正在比对图片内容去重…',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (_preview != null) ...[
                              Row(
                                children: [
                                  _buildStatChip(
                                    theme,
                                    '预计新增',
                                    '+${_preview!.uniqueToAddCount} 张',
                                  ),
                                  const SizedBox(width: 6),
                                  _buildStatChip(
                                    theme,
                                    '自动去重',
                                    '${_preview!.duplicateCount} 张',
                                  ),
                                  const SizedBox(width: 6),
                                  _buildStatChip(
                                    theme,
                                    '合并后共',
                                    '${_preview!.mergedTotalCount} 张',
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                            ],
                            Text(
                              '按图片内容（SHA-256）去重；重复图片保留目标库条目，并合并双方的参考资产勾选、备注与自定义名称。',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                                height: 1.4,
                              ),
                            ),
                            if (targetLib.isLinkedFolder) ...[
                              const SizedBox(height: 4),
                              Text(
                                '目标库为桌面直连文件夹，新增图片将同步写入该本地文件夹。',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: const Color(0xFF10B981),
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ],
                        ),
                ),
              ],
              const SizedBox(height: 8),
              SwitchListTile(
                key: const ValueKey('merge-delete-source-switch'),
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  '合并后删除来源库',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
                ),
                subtitle: Text(
                  _deleteSourceLibrary
                      ? (sourceLib?.isLinkedFolder == true
                          ? '取消来源文件夹关联（不删除电脑原文件），并自动更新跨库套组引用'
                          : '移除来源库并自动更新跨库套组引用（支持跨设备云同步）')
                      : '保留来源库不变，仅将其中不重复的图片复制到目标库',
                  style: const TextStyle(fontSize: 11.5),
                ),
                value: _deleteSourceLibrary,
                onChanged: _merging
                    ? null
                    : (v) => setState(() => _deleteSourceLibrary = v),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _merging ? null : () => Navigator.of(context).pop(null),
          child: const Text('取消'),
        ),
        FilledButton.icon(
          key: const ValueKey('merge-confirm-btn'),
          onPressed: canMerge ? _executeMerge : null,
          icon: _merging
              ? SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: theme.colorScheme.onPrimary,
                  ),
                )
              : const Icon(Icons.merge_rounded, size: 17),
          label: Text(_merging ? '合并中…' : '开始合并'),
        ),
      ],
    );
  }
}
