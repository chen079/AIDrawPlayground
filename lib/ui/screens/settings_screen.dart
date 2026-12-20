import 'dart:convert';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:uuid/uuid.dart';

import '../../domain/reference_presets.dart';
import '../../models/api_profile.dart';
import '../../models/app_settings.dart';
import '../../models/image_host_config.dart';
import '../../providers_api/provider_registry.dart';
import '../../services/background_keepalive_service.dart';
import '../../state/agent_controller.dart';
import '../../state/services_provider.dart';
import '../../state/tasks_controller.dart';
import '../theme/app_theme.dart';
import 'image_host_settings_screen.dart';

/// 现代化设置页：一键导入参考项目预置服务商、多配置管理、Android 后台保活诊断、备份恢复与致谢
class SettingsScreen extends ConsumerStatefulWidget {
  final bool autoOpenPresets;

  const SettingsScreen({super.key, this.autoOpenPresets = false});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  static const _uuid = Uuid();
  KeepAliveDiagnostics? _diagnostics;

  @override
  void initState() {
    super.initState();
    _refreshDiagnostics();
    if (widget.autoOpenPresets) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _openPresetsSheet();
      });
    }
  }

  Future<void> _refreshDiagnostics() async {
    final diag = await ref.read(keepAliveServiceProvider).inspectDiagnostics();
    if (mounted) setState(() => _diagnostics = diag);
  }

  Future<void> _openPresetsSheet() async {
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.82,
        maxChildSize: 0.95,
        builder: (_, sc) => ListView(
          controller: sc,
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 28),
          children: [
            Center(
              child: Container(
                width: 38,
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
            Text(
              '预置服务商模板库',
              style: Theme.of(context)
                  .textTheme
                  .titleLarge
                  ?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 4),
            Text(
              '完整适配参考项目内置与预置服务商，一键导入后只需填入你的 API Key 即可开画。',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
            ),
            const SizedBox(height: 14),
            for (final preset in ReferenceProviderPresets.allPresets)
              Container(
                margin: const EdgeInsets.only(bottom: 10),
                decoration: BoxDecoration(
                  color: Theme.of(context).cardColor,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: Theme.of(context).dividerColor),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 10,
                            height: 10,
                            decoration: BoxDecoration(
                              color: AppTheme.providerColor(preset.provider),
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              preset.name,
                              style: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: AppTheme.providerColor(preset.provider)
                                  .withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              preset.badge,
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                                color: AppTheme.providerColor(preset.provider),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        preset.description,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: Theme.of(context).colorScheme.onSurfaceVariant,
                              height: 1.4,
                            ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          if (preset.websiteUrl != null)
                            TextButton.icon(
                              onPressed: () => launchUrl(
                                Uri.parse(preset.websiteUrl!),
                                mode: LaunchMode.externalApplication,
                              ),
                              icon: const Icon(Icons.open_in_new_rounded, size: 14),
                              label: const Text(
                                '官网',
                                maxLines: 1,
                                softWrap: false,
                                style: TextStyle(fontSize: 12),
                              ),
                            ),
                          const Spacer(),
                          FilledButton.tonalIcon(
                            style: FilledButton.styleFrom(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                            ),
                            onPressed: () async {
                              if (preset.bundledCustomProvider != null) {
                                await ref
                                    .read(settingsProvider.notifier)
                                    .upsertCustomProvider(
                                      preset.bundledCustomProvider!,
                                    );
                              }
                              final draft = preset.toApiProfile(_uuid.v4());
                              if (!ctx.mounted) return;
                              Navigator.of(ctx).pop();
                              await _openProfileEditorImpl(
                                existing: draft,
                                isNewFromPreset: true,
                              );
                            },
                            icon: const Icon(Icons.add_rounded, size: 16),
                            label: const Text('添加并填 Key', maxLines: 1, softWrap: false),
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

  Future<void> _openProfileEditor([
    ApiProfile? existing,
  ]) async {
    await _openProfileEditorImpl(existing: existing);
  }

  Future<void> _openProfileEditorImpl({
    ApiProfile? existing,
    bool isNewFromPreset = false,
  }) async {
    final settings = ref.read(settingsProvider);
    final result = await Navigator.of(context).push<ApiProfile>(
      MaterialPageRoute(
        builder: (_) => _ProfileEditorScreen(
          initial: existing ??
              ApiProfile(
                id: _uuid.v4(),
                name: '新配置',
                provider: BuiltInProviders.openai,
                baseUrl: BuiltInProviders.defaultBaseUrl(BuiltInProviders.openai),
                apiKey: '',
                model: BuiltInProviders.defaultModel(BuiltInProviders.openai),
              ),
          customProviders: [
            ReferenceProviderPresets.apimartCustomProvider,
            ...settings.customProviders
                .where((c) => c.id != ReferenceProviderPresets.apimartProviderId),
          ],
        ),
      ),
    );
    if (result != null) {
      await ref.read(settingsProvider.notifier).upsertProfile(
            result,
            makeActive: existing == null || isNewFromPreset,
          );
    }
  }

  Future<void> _openCustomProviderEditor([CustomProviderDefinition? existing]) async {
    final ctrl = TextEditingController(
      text: const JsonEncoder.withIndent('  ').convert(
        (existing ?? ReferenceProviderPresets.apimartCustomProvider).toJson(),
      ),
    );
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(existing != null ? '编辑自定义服务商' : '导入自定义服务商 (JSON)'),
        content: SizedBox(
          width: double.maxFinite,
          child: TextField(
            controller: ctrl,
            maxLines: 16,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
            decoration: const InputDecoration(
              hintText: '粘贴与 gpt_image_playground 兼容的自定义服务商 JSON（支持 modelOverrides）',
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () async {
              try {
                final map = Map<String, dynamic>.from(jsonDecode(ctrl.text) as Map);
                final def = CustomProviderDefinition.fromJson(map);
                if (def.id.isEmpty) throw const FormatException('缺少 id 字段');
                await ref.read(settingsProvider.notifier).upsertCustomProvider(def);
                if (ctx.mounted) Navigator.of(ctx).pop();
              } catch (e) {
                if (ctx.mounted) {
                  ScaffoldMessenger.of(ctx).showSnackBar(
                    SnackBar(content: Text('JSON 格式错误：$e')),
                  );
                }
              }
            },
            child: const Text('保存'),
          ),
        ],
      ),
    );
  }

  Future<void> _exportBackup() async {
    try {
      final zip = await ref.read(backupServiceProvider).exportFullBackupZip();
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(zip.path)],
          text: 'AI Draw Playground 本地备份',
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('导出失败：$e')),
        );
      }
    }
  }

  Future<void> _importBackup() async {
    try {
      final picked = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: const ['zip', 'json'],
      );
      if (picked?.path == null) return;
      final summary = await ref
          .read(backupServiceProvider)
          .importBackupFile(File(picked!.path!));
      await ref.read(settingsProvider.notifier).load();
      await ref.read(tasksProvider.notifier).loadAndRecover();
      await ref.read(agentProvider.notifier).load();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '导入完成：${summary.importedTasks} 个任务、${summary.importedProfiles} 个配置、${summary.importedImages} 张图片',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('导入失败：$e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final theme = Theme.of(context);
    final diag = _diagnostics;

    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(14, 6, 14, 32),
        children: [
          // 快速导入 Reference 预置服务商卡片（纯色极简）
          Card(
            margin: EdgeInsets.zero,
            child: ListTile(
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
              leading: Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: theme.colorScheme.primary,
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(Icons.layers_outlined,
                    color: theme.colorScheme.onPrimary, size: 20),
              ),
              title: const Text(
                '一键导入预置服务商',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              subtitle: const Text(
                'APIMart · 摸鱼 AI · JuCodex · MaruCode · Sublyx · Gemini · fal.ai',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12),
              ),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: _openPresetsSheet,
            ),
          ),
          const SizedBox(height: 12),

          // 1. Android 后台保活与通知
          _SectionCard(
            title: 'Android 原生后台保活与通知',
            icon: Icons.shield_outlined,
            children: [
              if (diag != null && diag.isAndroid) ...[
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    _StatusChip(
                      label: diag.isNotificationPermissionGranted
                          ? '通知权限已授权'
                          : '点击授权通知',
                      ok: diag.isNotificationPermissionGranted,
                      onTap: () async {
                        await ref.read(notificationServiceProvider).requestPermission();
                        await _refreshDiagnostics();
                      },
                    ),
                    _StatusChip(
                      label: diag.isIgnoringBatteryOptimizations
                          ? '已忽略电池优化'
                          : '点击关闭电池优化',
                      ok: diag.isIgnoringBatteryOptimizations,
                      onTap: () async {
                        await ref
                            .read(keepAliveServiceProvider)
                            .requestIgnoreBatteryOptimization();
                        await _refreshDiagnostics();
                      },
                    ),
                    _StatusChip(
                      label: diag.isServiceRunning ? '前台保活运行中' : '前台保活就绪',
                      ok: true,
                    ),
                  ],
                ),
                const SizedBox(height: 8),
              ],
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('绘图时启用 Android 前台服务保活'),
                subtitle: const Text('自动持有前台服务、WakeLock 与 WiFi 锁，切后台/息屏不断联'),
                value: settings.enableForegroundKeepAlive,
                onChanged: (v) => ref
                    .read(settingsProvider.notifier)
                    .updateSettings(settings.copyWith(enableForegroundKeepAlive: v)),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('绘图时保持屏幕常亮'),
                value: settings.keepScreenAwakeWhileDrawing,
                onChanged: (v) => ref
                    .read(settingsProvider.notifier)
                    .updateSettings(settings.copyWith(keepScreenAwakeWhileDrawing: v)),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('生成完成通知策略'),
                subtitle: const Text('通知栏直接展示成图 BigPicture 预览'),
                trailing: DropdownButton<NotificationPolicy>(
                  value: settings.notificationPolicy,
                  underline: const SizedBox.shrink(),
                  items: const [
                    DropdownMenuItem(value: NotificationPolicy.always, child: Text('始终通知')),
                    DropdownMenuItem(
                        value: NotificationPolicy.backgroundOnly, child: Text('仅后台时')),
                    DropdownMenuItem(value: NotificationPolicy.off, child: Text('关闭')),
                  ],
                  onChanged: (v) async {
                    if (v == null) return;
                    if (v != NotificationPolicy.off) {
                      await ref.read(notificationServiceProvider).requestPermission();
                    }
                    await ref
                        .read(settingsProvider.notifier)
                        .updateSettings(settings.copyWith(notificationPolicy: v));
                    await _refreshDiagnostics();
                  },
                ),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('生成完成自动保存到系统相册'),
                subtitle: const Text('保存到 Pictures/AIDrawPlayground'),
                value: settings.autoSaveToGallery,
                onChanged: (v) => ref
                    .read(settingsProvider.notifier)
                    .updateSettings(settings.copyWith(autoSaveToGallery: v)),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // 2. 我的 API 配置列表
          _SectionCard(
            title: '我的 API 配置',
            icon: Icons.api_rounded,
            trailing: TextButton.icon(
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                visualDensity: VisualDensity.compact,
              ),
              onPressed: () => _openProfileEditor(),
              icon: const Icon(Icons.add_rounded, size: 16),
              label: const Text('手动新增', maxLines: 1, softWrap: false),
            ),
            children: [
              for (final p in settings.profiles)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: AppTheme.providerColor(p.provider).withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(10),
                      border: p.id == settings.activeProfileId
                          ? Border.all(
                              color: AppTheme.providerColor(p.provider),
                              width: 1.5,
                            )
                          : null,
                    ),
                    child: Icon(
                      p.id == settings.activeProfileId
                          ? Icons.check_rounded
                          : Icons.hub_outlined,
                      size: 18,
                      color: AppTheme.providerColor(p.provider),
                    ),
                  ),
                  title: Text(p.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text(
                    '${BuiltInProviders.displayName(p.provider)} · ${p.activeModel}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        icon: const Icon(Icons.edit_outlined, size: 19),
                        onPressed: () => _openProfileEditor(p),
                      ),
                      if (settings.profiles.length > 1)
                        IconButton(
                          icon: const Icon(Icons.delete_outline_rounded, size: 19),
                          onPressed: () =>
                              ref.read(settingsProvider.notifier).deleteProfile(p.id),
                        ),
                    ],
                  ),
                  onTap: () => ref.read(settingsProvider.notifier).selectProfile(p.id),
                ),
            ],
          ),
          const SizedBox(height: 12),

          // 3. 自定义 HTTP 服务商
          _SectionCard(
            title: '自定义 HTTP 服务商（支持 modelOverrides）',
            icon: Icons.extension_outlined,
            trailing: TextButton.icon(
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                visualDensity: VisualDensity.compact,
              ),
              onPressed: () => _openCustomProviderEditor(),
              icon: const Icon(Icons.add_rounded, size: 16),
              label: const Text('导入 JSON', maxLines: 1, softWrap: false),
            ),
            children: [
              if (settings.customProviders.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Text(
                    '已内置 APIMart 与 sub2api（异步）模板；也可以导入任意与 gpt_image_playground 兼容的 JSON 自定义服务商。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                )
              else
                for (final cp in settings.customProviders)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(cp.name),
                    subtitle: Text(
                      'ID: ${cp.id} · ${cp.modelOverrides.length} 条模型覆写规则',
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          icon: const Icon(Icons.edit_outlined, size: 18),
                          onPressed: () => _openCustomProviderEditor(cp),
                        ),
                        IconButton(
                          icon: const Icon(Icons.delete_outline_rounded, size: 18),
                          onPressed: () => ref
                              .read(settingsProvider.notifier)
                              .deleteCustomProvider(cp.id),
                        ),
                      ],
                    ),
                  ),
            ],
          ),
          const SizedBox(height: 12),

          // 3.5 图床直链上传配置（Lsky Pro 等）
          Card(
            margin: EdgeInsets.zero,
            child: ListTile(
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
              leading: Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.cloud_upload_outlined, size: 20),
              ),
              title: const Text(
                '图床直链上传 (Lsky Pro 等)',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              subtitle: Text(
                settings.imageHost.isConfigured
                    ? '已启用 · ${ImageHostTypes.displayName(settings.imageHost.type)}'
                    : '未启用 · 适配不支持 Base64 图片上传的供应商',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12),
              ),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => const ImageHostSettingsScreen(),
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),

          // 4. 绘图与外观偏好
          _SectionCard(
            title: '绘图偏好与外观',
            icon: Icons.palette_outlined,
            children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('界面主题'),
                trailing: DropdownButton<ThemeMode>(
                  value: settings.themeMode,
                  underline: const SizedBox.shrink(),
                  items: const [
                    DropdownMenuItem(value: ThemeMode.dark, child: Text('深色')),
                    DropdownMenuItem(value: ThemeMode.light, child: Text('浅色')),
                    DropdownMenuItem(value: ThemeMode.system, child: Text('跟随系统')),
                  ],
                  onChanged: (v) {
                    if (v != null) {
                      ref
                          .read(settingsProvider.notifier)
                          .updateSettings(settings.copyWith(themeMode: v));
                    }
                  },
                ),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('提交后自动清空输入框'),
                value: settings.clearInputAfterSubmit,
                onChanged: (v) => ref
                    .read(settingsProvider.notifier)
                    .updateSettings(settings.copyWith(clearInputAfterSubmit: v)),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('启用多提示词批量提交'),
                subtitle: const Text('提示词之间空两行即可批量并发或排队生图'),
                value: settings.batchPromptEnabled,
                onChanged: (v) => ref
                    .read(settingsProvider.notifier)
                    .updateSettings(settings.copyWith(batchPromptEnabled: v)),
              ),
              if (settings.batchPromptEnabled)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('批量并发数量'),
                  trailing: DropdownButton<int>(
                    value: settings.batchConcurrency,
                    underline: const SizedBox.shrink(),
                    items: [
                      for (final n in [1, 2, 3, 4, 6])
                        DropdownMenuItem(value: n, child: Text('$n 并发')),
                    ],
                    onChanged: (v) {
                      if (v != null) {
                        ref
                            .read(settingsProvider.notifier)
                            .updateSettings(settings.copyWith(batchConcurrency: v));
                      }
                    },
                  ),
                ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Agent 文本对话配置（可选）'),
                subtitle: const Text('留空则直接用当前图像配置多轮创作'),
                trailing: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 148),
                  child: DropdownButton<String?>(
                    value: settings.agentTextProfileId,
                    isExpanded: true,
                    underline: const SizedBox.shrink(),
                    items: [
                      const DropdownMenuItem<String?>(
                        value: null,
                        child: Text('未单独配置', maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      for (final p in settings.profiles)
                        DropdownMenuItem<String?>(
                          value: p.id,
                          child: Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                        ),
                    ],
                    onChanged: (v) => ref.read(settingsProvider.notifier).updateSettings(
                          v == null
                              ? settings.copyWith(clearAgentTextProfile: true)
                              : settings.copyWith(agentTextProfileId: v),
                        ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // 5. 本地数据与备份
          _SectionCard(
            title: '本地数据与备份',
            icon: Icons.backup_outlined,
            children: [
              LayoutBuilder(
                builder: (context, constraints) {
                  final textScale =
                      MediaQuery.textScalerOf(context).scale(14.0) / 14.0;
                  final effectiveWidth =
                      constraints.maxWidth / textScale.clamp(1.0, 2.0);
                  final compactPadding = const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 10,
                  );

                  final exportBtn = OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(padding: compactPadding),
                    onPressed: _exportBackup,
                    icon: const Icon(Icons.upload_file_rounded, size: 17),
                    label: const FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text('导出备份', maxLines: 1, softWrap: false),
                    ),
                  );

                  final importBtn = OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(padding: compactPadding),
                    onPressed: _importBackup,
                    icon: const Icon(Icons.download_for_offline_outlined, size: 17),
                    label: const FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text('导入备份', maxLines: 1, softWrap: false),
                    ),
                  );

                  if (effectiveWidth < 240) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        exportBtn,
                        const SizedBox(height: 8),
                        importBtn,
                      ],
                    );
                  }

                  return Row(
                    children: [
                      Expanded(child: exportBtn),
                      const SizedBox(width: 10),
                      Expanded(child: importBtn),
                    ],
                  );
                },
              ),
            ],
          ),
          const SizedBox(height: 12),

          // 6. 致谢与关于
          _SectionCard(
            title: '关于与致谢',
            icon: Icons.favorite_outline_rounded,
            children: [
              Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: Image.asset(
                      'assets/icon/app_icon.png',
                      width: 52,
                      height: 52,
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => Container(
                        width: 52,
                        height: 52,
                        color: theme.colorScheme.surfaceContainerHighest,
                        child: const Icon(Icons.brush_rounded),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'AI Draw Playground',
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                        ),
                        SizedBox(height: 2),
                        Text(
                          'v1.2.4 · Flutter Android 优先 AI 绘画客户端',
                          style: TextStyle(fontSize: 12, color: Colors.grey),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.code_rounded),
                title: const Text('CookSleep / gpt_image_playground'),
                subtitle: const Text('MIT License · 核心参考项目与多服务商/预置协议设计来源'),
                trailing: const Icon(Icons.open_in_new_rounded, size: 16),
                onTap: () => launchUrl(
                  Uri.parse('https://github.com/CookSleep/gpt_image_playground'),
                  mode: LaunchMode.externalApplication,
                ),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.article_outlined),
                title: const Text('查看第三方开源组件许可'),
                subtitle: const Text(
                    'Flutter, Riverpod, Dio, sqflite, flutter_foreground_task, flutter_local_notifications 等'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => showLicensePage(
                  context: context,
                  applicationName: 'AI Draw Playground',
                  applicationVersion: '1.2.4',
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SectionCard extends StatelessWidget {
  final String title;
  final IconData icon;
  final Widget? trailing;
  final List<Widget> children;

  const _SectionCard({
    required this.title,
    required this.icon,
    this.trailing,
    required this.children,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 18, color: theme.colorScheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    style: theme.textTheme.titleSmall
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
                ?trailing,
              ],
            ),
            const SizedBox(height: 8),
            ...children,
          ],
        ),
      ),
    );
  }
}

class _StatusChip extends StatelessWidget {
  final String label;
  final bool ok;
  final VoidCallback? onTap;

  const _StatusChip({required this.label, required this.ok, this.onTap});

  @override
  Widget build(BuildContext context) {
    final color = ok ? Colors.greenAccent.shade400 : Colors.orangeAccent;
    return ActionChip(
      avatar: Icon(
        ok ? Icons.check_circle_outline_rounded : Icons.warning_amber_rounded,
        size: 16,
        color: color,
      ),
      label: Text(label, style: const TextStyle(fontSize: 12)),
      onPressed: onTap ?? () {},
    );
  }
}

class _ProfileEditorScreen extends ConsumerStatefulWidget {
  final ApiProfile initial;
  final List<CustomProviderDefinition> customProviders;

  const _ProfileEditorScreen({
    required this.initial,
    required this.customProviders,
  });

  @override
  ConsumerState<_ProfileEditorScreen> createState() => _ProfileEditorScreenState();
}

class _ProfileEditorScreenState extends ConsumerState<_ProfileEditorScreen> {
  late TextEditingController _nameCtrl;
  late TextEditingController _baseUrlCtrl;
  late TextEditingController _apiKeyCtrl;
  late TextEditingController _modelCtrl;
  late TextEditingController _timeoutCtrl;
  late String _provider;
  late ApiMode _apiMode;
  late bool _streamImages;
  late bool _b64Json;
  bool _obscureKey = true;
  bool _fetchingModels = false;

  @override
  void initState() {
    super.initState();
    final p = widget.initial;
    _nameCtrl = TextEditingController(text: p.name);
    _baseUrlCtrl = TextEditingController(text: p.baseUrl);
    _apiKeyCtrl = TextEditingController(text: p.apiKey);
    _modelCtrl = TextEditingController(text: p.model);
    _timeoutCtrl = TextEditingController(text: '${p.timeout}');
    _provider = p.provider;
    _apiMode = p.apiMode;
    _streamImages = p.streamImages;
    _b64Json = p.responseFormatB64Json;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _baseUrlCtrl.dispose();
    _apiKeyCtrl.dispose();
    _modelCtrl.dispose();
    _timeoutCtrl.dispose();
    super.dispose();
  }

  ApiProfile _buildDraft() {
    return widget.initial.copyWith(
      name: _nameCtrl.text.trim().isEmpty ? '未命名配置' : _nameCtrl.text.trim(),
      provider: _provider,
      baseUrl: _baseUrlCtrl.text.trim(),
      apiKey: _apiKeyCtrl.text.trim(),
      model: _modelCtrl.text.trim(),
      timeout: int.tryParse(_timeoutCtrl.text.trim()) ?? 600,
      apiMode: _apiMode,
      streamImages: _streamImages,
      responseFormatB64Json: _b64Json,
    );
  }

  Future<void> _fetchModels() async {
    setState(() => _fetchingModels = true);
    try {
      final models = await ProviderRegistry.fetchModels(
        _buildDraft(),
        ref.read(settingsProvider),
      );
      if (!mounted) return;
      if (models.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('未拉取到可用模型')),
        );
        return;
      }
      final selected = Set<String>.from(_buildDraft().modelList);
      await showModalBottomSheet(
        context: context,
        isScrollControlled: true,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setModal) => SafeArea(
            child: DraggableScrollableSheet(
              expand: false,
              initialChildSize: 0.7,
              builder: (_, sc) => Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
                    child: Row(
                      children: [
                        Text('已拉取 ${models.length} 个模型',
                            style: const TextStyle(fontWeight: FontWeight.w700)),
                        const Spacer(),
                        FilledButton(
                          onPressed: () {
                            _modelCtrl.text = selected.join(', ');
                            Navigator.of(ctx).pop();
                          },
                          child: const Text('确认'),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: ListView.builder(
                      controller: sc,
                      itemCount: models.length,
                      itemBuilder: (_, idx) {
                        final m = models[idx];
                        return CheckboxListTile(
                          dense: true,
                          title: Text(m),
                          value: selected.contains(m),
                          onChanged: (v) {
                            setModal(() {
                              if (v == true) {
                                selected.add(m);
                              } else {
                                selected.remove(m);
                              }
                            });
                          },
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('拉取模型失败：$e')),
        );
      }
    } finally {
      if (mounted) setState(() => _fetchingModels = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final providerItems = <DropdownMenuItem<String>>[
      for (final id in BuiltInProviders.all)
        DropdownMenuItem(value: id, child: Text(BuiltInProviders.displayName(id))),
      for (final cp in widget.customProviders)
        DropdownMenuItem(value: cp.id, child: Text('${cp.name}（预置/自定义）')),
    ];

    return Scaffold(
      appBar: AppBar(
        title: const Text('编辑 API 配置'),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(context).pop(_buildDraft()),
            child: const Text('保存'),
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _nameCtrl,
            decoration: const InputDecoration(labelText: '配置名称'),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            initialValue: providerItems.any((e) => e.value == _provider)
                ? _provider
                : BuiltInProviders.openai,
            decoration: const InputDecoration(labelText: '服务商类型'),
            items: providerItems,
            onChanged: (v) {
              if (v == null) return;
              setState(() {
                _provider = v;
                if (v == ReferenceProviderPresets.apimartProviderId) {
                  _baseUrlCtrl.text = 'https://api.apimart.ai/v1';
                  _modelCtrl.text =
                      'gpt-image-2.6-sunburst, gpt-image-2.6-flare, gemini-nano-banana-2.1, seedream-5-5, grok-imagine-image-2.0';
                } else {
                  final defUrl = BuiltInProviders.defaultBaseUrl(v);
                  if (defUrl.isNotEmpty) _baseUrlCtrl.text = defUrl;
                  _modelCtrl.text = BuiltInProviders.defaultModel(v, apiMode: _apiMode.name);
                }
              });
            },
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _baseUrlCtrl,
            decoration: const InputDecoration(
              labelText: 'API Base URL',
              hintText: 'https://api.openai.com/v1',
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _apiKeyCtrl,
            obscureText: _obscureKey,
            autofocus: widget.initial.apiKey.isEmpty,
            decoration: InputDecoration(
              labelText: 'API Key',
              hintText: '粘贴你的服务商 API Key',
              suffixIcon: IconButton(
                icon: Icon(_obscureKey
                    ? Icons.visibility_outlined
                    : Icons.visibility_off_outlined),
                onPressed: () => setState(() => _obscureKey = !_obscureKey),
              ),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _modelCtrl,
            maxLines: 2,
            decoration: InputDecoration(
              labelText: '模型列表（逗号分隔）',
              suffixIcon: IconButton(
                tooltip: '从接口拉取模型',
                onPressed: _fetchingModels ? null : _fetchModels,
                icon: _fetchingModels
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.cloud_download_outlined),
              ),
            ),
          ),
          const SizedBox(height: 12),
          if (_provider == BuiltInProviders.openai ||
              _provider == BuiltInProviders.newApi)
            DropdownButtonFormField<ApiMode>(
              initialValue: _apiMode,
              decoration: const InputDecoration(labelText: 'OpenAI 接口模式'),
              items: const [
                DropdownMenuItem(
                    value: ApiMode.images, child: Text('Images API (/images/generations)')),
                DropdownMenuItem(
                    value: ApiMode.responses, child: Text('Responses API (/responses)')),
              ],
              onChanged: (v) {
                if (v != null) setState(() => _apiMode = v);
              },
            ),
          const SizedBox(height: 12),
          TextField(
            controller: _timeoutCtrl,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: '请求超时时间（秒，建议 300-600）'),
          ),
          const SizedBox(height: 8),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('启用流式生图预览 (SSE)'),
            subtitle: const Text('支持 OpenAI 与 Google Gemini 实时展示中间生成图'),
            value: _streamImages,
            onChanged: (v) => setState(() => _streamImages = v),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('请求返回 Base64 (b64_json)'),
            subtitle: const Text('适用于返回临时外链容易过期的中转服务商'),
            value: _b64Json,
            onChanged: (v) => setState(() => _b64Json = v),
          ),
        ],
      ),
    );
  }
}
