import 'dart:convert';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:uuid/uuid.dart';

import '../../models/api_profile.dart';
import '../../models/app_settings.dart';
import '../../providers_api/provider_registry.dart';
import '../../services/background_keepalive_service.dart';
import '../../state/agent_controller.dart';
import '../../state/services_provider.dart';
import '../../state/tasks_controller.dart';

/// 设置页：多供应商 API 配置、自定义 HTTP 供应商、Android 后台保活与通知诊断、备份恢复与开源致谢
class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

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
  }

  Future<void> _refreshDiagnostics() async {
    final diag = await ref.read(keepAliveServiceProvider).inspectDiagnostics();
    if (mounted) setState(() => _diagnostics = diag);
  }

  Future<void> _openProfileEditor([ApiProfile? existing]) async {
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
          customProviders: settings.customProviders,
        ),
      ),
    );
    if (result != null) {
      await ref
          .read(settingsProvider.notifier)
          .upsertProfile(result, makeActive: existing == null);
    }
  }

  Future<void> _openCustomProviderEditor([CustomProviderDefinition? existing]) async {
    final ctrl = TextEditingController(
      text: const JsonEncoder.withIndent('  ').convert(
        (existing ?? CustomProviderDefinition.sub2apiBuiltin).toJson(),
      ),
    );
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(existing != null ? '编辑自定义服务商' : '新增自定义服务商 (JSON)'),
        content: SizedBox(
          width: double.maxFinite,
          child: TextField(
            controller: ctrl,
            maxLines: 16,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
            decoration: const InputDecoration(
              hintText: '粘贴与 gpt_image_playground 兼容的自定义服务商 JSON',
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
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 32),
        children: [
          // 1. Android 后台保活与通知状态卡片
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
                      label: diag.isNotificationPermissionGranted ? '通知权限已授权' : '通知权限未授权',
                      ok: diag.isNotificationPermissionGranted,
                      onTap: () async {
                        await ref.read(notificationServiceProvider).requestPermission();
                        await _refreshDiagnostics();
                      },
                    ),
                    _StatusChip(
                      label: diag.isIgnoringBatteryOptimizations ? '已忽略电池优化' : '建议关闭电池优化',
                      ok: diag.isIgnoringBatteryOptimizations,
                      onTap: () async {
                        await ref
                            .read(keepAliveServiceProvider)
                            .requestIgnoreBatteryOptimization();
                        await _refreshDiagnostics();
                      },
                    ),
                    _StatusChip(
                      label: diag.isServiceRunning ? '前台服务保活中' : '前台服务待命',
                      ok: true,
                    ),
                  ],
                ),
                const SizedBox(height: 8),
              ],
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('绘图时启用 Android 前台服务保活'),
                subtitle: const Text('生成期间自动持有前台服务、WakeLock 与 WiFi 锁，切后台/息屏不断联'),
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
                subtitle: const Text('支持在通知栏直接展示生成图片预览'),
                trailing: DropdownButton<NotificationPolicy>(
                  value: settings.notificationPolicy,
                  underline: const SizedBox.shrink(),
                  items: const [
                    DropdownMenuItem(value: NotificationPolicy.always, child: Text('始终通知')),
                    DropdownMenuItem(value: NotificationPolicy.backgroundOnly, child: Text('仅后台时')),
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

          // 2. API 配置列表
          _SectionCard(
            title: 'API 服务商配置',
            icon: Icons.api_rounded,
            trailing: TextButton.icon(
              onPressed: () => _openProfileEditor(),
              icon: const Icon(Icons.add_rounded, size: 16),
              label: const Text('新增'),
            ),
            children: [
              for (final p in settings.profiles)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    p.id == settings.activeProfileId
                        ? Icons.radio_button_checked_rounded
                        : Icons.radio_button_off_rounded,
                    color: p.id == settings.activeProfileId
                        ? theme.colorScheme.primary
                        : null,
                  ),
                  title: Text(p.name),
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
            title: '自定义 HTTP 服务商',
            icon: Icons.extension_outlined,
            trailing: TextButton.icon(
              onPressed: () => _openCustomProviderEditor(),
              icon: const Icon(Icons.add_rounded, size: 16),
              label: const Text('导入 JSON'),
            ),
            children: [
              if (settings.customProviders.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    '暂无自定义服务商。兼容 gpt_image_playground 的 http-image 模板配置，可接入任意同步或异步中转接口。',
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
                    subtitle: Text('ID: ${cp.id} · ${cp.submit.path}'),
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

          // 4. 绘图与外观偏好
          _SectionCard(
            title: '绘图偏好与外观',
            icon: Icons.tune_rounded,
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
                trailing: DropdownButton<String?>(
                  value: settings.agentTextProfileId,
                  underline: const SizedBox.shrink(),
                  items: [
                    const DropdownMenuItem<String?>(value: null, child: Text('未单独配置')),
                    for (final p in settings.profiles)
                      DropdownMenuItem<String?>(value: p.id, child: Text(p.name)),
                  ],
                  onChanged: (v) => ref.read(settingsProvider.notifier).updateSettings(
                        v == null
                            ? settings.copyWith(clearAgentTextProfile: true)
                            : settings.copyWith(agentTextProfileId: v),
                      ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // 5. 数据备份
          _SectionCard(
            title: '本地数据与备份',
            icon: Icons.backup_outlined,
            children: [
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _exportBackup,
                      icon: const Icon(Icons.upload_file_rounded, size: 18),
                      label: const Text('导出 ZIP 备份'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _importBackup,
                      icon: const Icon(Icons.download_for_offline_outlined, size: 18),
                      label: const Text('导入备份'),
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 12),

          // 6. 致谢与关于
          _SectionCard(
            title: '关于与致谢',
            icon: Icons.favorite_outline_rounded,
            children: [
              const Text(
                'AI Draw Playground (Flutter Android 优先版)\n'
                '本项目在产品设计、多供应商适配协议与交互体验上深受以下开源项目启发与参考，特此致谢：',
                style: TextStyle(fontSize: 13, height: 1.5),
              ),
              const SizedBox(height: 8),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.code_rounded),
                title: const Text('CookSleep / gpt_image_playground'),
                subtitle: const Text('MIT License · 核心参考项目与多服务商协议设计参考'),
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
                subtitle: const Text('Flutter, Riverpod, Dio, sqflite, flutter_foreground_task, flutter_local_notifications 等'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => showLicensePage(
                  context: context,
                  applicationName: 'AI Draw Playground',
                  applicationVersion: '1.0.0',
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
                    style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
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
        DropdownMenuItem(value: cp.id, child: Text('${cp.name}（自定义）')),
    ];

    return Scaffold(
      appBar: AppBar(
        title: const Text('编辑 API 配置'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(_buildDraft()),
            child: const Text('保存'),
          ),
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
                final defUrl = BuiltInProviders.defaultBaseUrl(v);
                if (defUrl.isNotEmpty) _baseUrlCtrl.text = defUrl;
                _modelCtrl.text = BuiltInProviders.defaultModel(v, apiMode: _apiMode.name);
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
            decoration: InputDecoration(
              labelText: 'API Key',
              suffixIcon: IconButton(
                icon: Icon(_obscureKey ? Icons.visibility_outlined : Icons.visibility_off_outlined),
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
          if (_provider == BuiltInProviders.openai || _provider == BuiltInProviders.newApi)
            DropdownButtonFormField<ApiMode>(
              initialValue: _apiMode,
              decoration: const InputDecoration(labelText: 'OpenAI 接口模式'),
              items: const [
                DropdownMenuItem(value: ApiMode.images, child: Text('Images API (/images/generations)')),
                DropdownMenuItem(value: ApiMode.responses, child: Text('Responses API (/responses)')),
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
