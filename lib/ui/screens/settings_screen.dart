import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:uuid/uuid.dart';

import '../../domain/app_strings.dart';
import '../../domain/config_link_parser.dart';
import '../../domain/model_support.dart';
import '../../domain/reference_presets.dart';
import '../../models/api_profile.dart';
import '../../models/app_settings.dart';
import '../../models/cloud_sync_config.dart';
import '../../models/image_host_config.dart';
import '../../providers_api/provider_registry.dart';
import '../../services/app_update_service.dart';
import '../../services/background_keepalive_service.dart';
import '../../services/gallery_saver_service.dart';
import '../../state/services_provider.dart';
import '../theme/app_theme.dart';
import '../widgets/app_toast.dart';
import '../widgets/confirm_dialog.dart';
import 'cloud_sync_screen.dart';
import 'image_host_settings_screen.dart';
import 'settings_subpages.dart';

/// 精简分组设置中心：
/// - 所有偏好开关、主题与语言均「即时生效自动保存」，无需额外点保存或弹未保存提示；
/// - 将长表单与进阶项（绘图与重试、TagComplete 补全、Agent、自定义服务商、本地存储备份）分流至清晰子页；
/// - 仅在凭据/表单编辑页保留显式「保存」，防止输入一半被误存。
class SettingsScreen extends ConsumerStatefulWidget {
  final bool autoOpenPresets;

  const SettingsScreen({super.key, this.autoOpenPresets = false});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  static const _uuid = Uuid();
  KeepAliveDiagnostics? _diagnostics;
  ({int imageCount, int imageBytes, int dbBytes})? _storageStats;
  bool _checkingUpdate = false;

  @override
  void initState() {
    super.initState();
    _refreshDiagnostics();
    _refreshStorageStats();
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

  Future<void> _refreshStorageStats() async {
    try {
      final imgStats = await ref.read(imageStoreProvider).getStorageStats();
      final dbBytes = await ref.read(localDatabaseProvider).getDatabaseSizeBytes();
      if (mounted) {
        setState(() {
          _storageStats = (
            imageCount: imgStats.count,
            imageBytes: imgStats.bytes,
            dbBytes: dbBytes,
          );
        });
      }
    } catch (_) {}
  }

  Future<void> _importFromConfigLink() async {
    final clip = await Clipboard.getData(Clipboard.kTextPlain);
    final ctrl = TextEditingController(text: clip?.text?.trim() ?? '');
    if (!mounted) {
      ctrl.dispose();
      return;
    }
    final raw = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('从链接 / JSON 导入配置'),
        content: TextField(
          controller: ctrl,
          maxLines: 5,
          decoration: const InputDecoration(
            hintText: '粘贴 ?apiUrl=...&apiKey=... 或 ?settings=... 分享链接（兼容 New API）',
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('取消')),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            child: const Text('解析预览'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (raw == null || raw.isEmpty || !mounted) return;

    try {
      final parsed = ConfigLinkParser.parseInput(raw, ref.read(settingsProvider));
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(parsed.isUpdate ? '确认更新现有配置' : '确认导入新配置'),
          content: SizedBox(
            width: double.maxFinite,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (parsed.diffs.isEmpty)
                    const Text('未检测到与当前配置的字段差异。')
                  else
                    for (final d in parsed.diffs)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Text(
                          '${d.field}：${d.before} → ${d.after}',
                          style: const TextStyle(fontSize: 12.5, height: 1.4),
                        ),
                      ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('确认导入')),
          ],
        ),
      );
      if (ok != true || !mounted) return;
      for (final cp in parsed.customProviders) {
        await ref.read(settingsProvider.notifier).upsertCustomProvider(cp);
      }
      for (var i = 0; i < parsed.profiles.length; i++) {
        await ref.read(settingsProvider.notifier).upsertProfile(
              parsed.profiles[i],
              makeActive: i == 0,
            );
      }
      if (mounted) {
        AppToast.success(context, '已导入 ${parsed.profiles.length} 个配置');
      }
    } catch (e) {
      if (mounted) AppToast.error(context, '链接解析失败：$e');
    }
  }

  Future<void> _copyProfileShareLink(ApiProfile profile) async {
    final includeKey = await ConfirmDialog.show(
      context,
      title: '复制配置分享链接',
      content: '是否同时在链接中包含 API Key？（分享给他人时建议选「仅配置」）',
      confirmLabel: '包含 Key',
      cancelLabel: '仅配置',
    );
    if (!mounted) return;
    final cp = ref.read(settingsProvider).customProviderById(profile.provider);
    final link = ConfigLinkParser.buildShareLink(
      profile,
      customProvider: BuiltInProviders.isBuiltIn(profile.provider) ? null : cp,
      includeApiKey: includeKey,
    );
    await Clipboard.setData(ClipboardData(text: link));
    if (mounted) {
      AppToast.success(context, '已复制配置分享链接到剪贴板', icon: Icons.link_rounded);
    }
  }

  Future<void> _checkUpdatesNow() async {
    setState(() => _checkingUpdate = true);
    try {
      final release = await ref.read(appUpdateServiceProvider).checkForUpdate();
      if (!mounted) return;
      if (release == null) {
        AppToast.success(context, '当前已是最新版本 (v${AppUpdateService.currentVersion})');
        return;
      }
      await showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('发现新版本 v${release.version}'),
          content: SingleChildScrollView(
            child: Text(
              release.releaseNotes.isNotEmpty
                  ? release.releaseNotes
                  : 'GitHub Releases 已发布新版本，点击下方按钮下载更新。',
              style: Theme.of(ctx).textTheme.bodySmall?.copyWith(height: 1.5),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('关闭')),
            FilledButton.icon(
              onPressed: () {
                Navigator.of(ctx).pop();
                launchUrl(
                  Uri.parse(release.preferredDownloadUrl ?? release.htmlUrl),
                  mode: LaunchMode.externalApplication,
                );
              },
              icon: const Icon(Icons.download_rounded, size: 16),
              label: Text(release.preferredDownloadLabel),
            ),
          ],
        ),
      );
    } catch (e) {
      if (mounted) AppToast.error(context, '检查更新失败：$e');
    } finally {
      if (mounted) setState(() => _checkingUpdate = false);
    }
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
              '一键导入常用服务商预设，只需填入 API Key 即可开始绘画。',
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

  Future<void> _openProfileEditor([ApiProfile? existing]) async {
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
      final makeActive = existing == null || isNewFromPreset;
      await ref.read(settingsProvider.notifier).upsertProfile(
            result,
            makeActive: makeActive,
          );
      if (mounted) {
        AppToast.success(context, 'API 配置已保存');
      }
    }
  }

  String _agentModeSummary(AppSettings s) {
    final modeText = switch (s.agentApiConfigMode) {
      AgentApiConfigMode.off => '沿用当前',
      AgentApiConfigMode.native => '原生模式',
      AgentApiConfigMode.hybrid => '混合拆分',
    };
    return '$modeText · 最多 ${s.agentMaxToolRounds} 轮';
  }

  String _creationSummary(AppSettings s, AppStrings str) {
    final retryPart = s.networkAutoRetryCount > 0
        ? (str.isEnglish
            ? 'Auto-retry ${s.networkAutoRetryCount}×'
            : '网络自动重试 ${s.networkAutoRetryCount} 次')
        : (str.isEnglish ? 'Auto-retry off' : '自动重试已关');
    final batchPart = s.batchPromptEnabled
        ? (str.isEnglish ? 'Batch on' : '批量已开')
        : (str.isEnglish ? 'Batch off' : '批量已关');
    return '$retryPart · $batchPart';
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final notifier = ref.read(settingsProvider.notifier);
    final theme = Theme.of(context);
    final diag = _diagnostics;
    final str = AppStrings.of(context, settings.language);
    final notificationsEnabled =
        settings.notificationPolicy != NotificationPolicy.off;

    final storageSubtitle = _storageStats == null
        ? (str.isEnglish ? 'Backup, import & cache cleanup' : '导出备份、导入恢复与缓存清理')
        : (str.isEnglish
            ? '${DataManagementScreen.formatBytes(_storageStats!.imageBytes + _storageStats!.dbBytes)} · ${_storageStats!.imageCount} images'
            : '已占用 ${DataManagementScreen.formatBytes(_storageStats!.imageBytes + _storageStats!.dbBytes)} · ${_storageStats!.imageCount} 张本地图片');

    return Scaffold(
      appBar: AppBar(title: Text(str.settings)),
      body: SettingsPageBody(
        children: [
          // 1. 模型与服务（核心 API 配置 + 扩展服务导航）
          SettingsSectionCard(
            title: str.myProfilesSection,
            icon: Icons.api_rounded,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: str.presetsImportTitle,
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.layers_outlined, size: 19),
                  onPressed: _openPresetsSheet,
                ),
                IconButton(
                  tooltip: '从链接导入配置',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.link_rounded, size: 19),
                  onPressed: _importFromConfigLink,
                ),
                TextButton.icon(
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: () => _openProfileEditor(),
                  icon: const Icon(Icons.add_rounded, size: 16),
                  label: const Text('新增', maxLines: 1, softWrap: false),
                ),
              ],
            ),
            children: [
              for (var idx = 0; idx < settings.profiles.length; idx++)
                Builder(
                  builder: (_) {
                    final p = settings.profiles[idx];
                    final isActive = p.id == settings.activeProfileId;
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          color: AppTheme.providerColor(p.provider).withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(10),
                          border: isActive
                              ? Border.all(
                                  color: AppTheme.providerColor(p.provider),
                                  width: 1.5,
                                )
                              : null,
                        ),
                        child: Icon(
                          isActive ? Icons.check_rounded : Icons.hub_outlined,
                          size: 18,
                          color: AppTheme.providerColor(p.provider),
                        ),
                      ),
                      title: Text(p.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '${BuiltInProviders.displayName(p.provider, isEnglish: str.isEnglish)} · ${p.activeModel}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          if (p.description != null && p.description!.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 3),
                              child: MarkdownBody(
                                data: p.description!,
                                shrinkWrap: true,
                                styleSheet: MarkdownStyleSheet.fromTheme(theme).copyWith(
                                  p: theme.textTheme.bodySmall?.copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                    fontSize: 11.5,
                                  ),
                                ),
                                onTapLink: (_, href, _) {
                                  if (href != null) {
                                    launchUrl(
                                      Uri.parse(href),
                                      mode: LaunchMode.externalApplication,
                                    );
                                  }
                                },
                              ),
                            ),
                        ],
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: '编辑',
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(Icons.edit_outlined, size: 19),
                            onPressed: () => _openProfileEditor(p),
                          ),
                          PopupMenuButton<String>(
                            padding: EdgeInsets.zero,
                            icon: const Icon(Icons.more_vert_rounded, size: 19),
                            onSelected: (action) async {
                              if (action == 'share') {
                                await _copyProfileShareLink(p);
                              } else if (action == 'up') {
                                await notifier.moveProfile(idx, idx - 1);
                              } else if (action == 'down') {
                                await notifier.moveProfile(idx, idx + 1);
                              } else if (action == 'delete') {
                                final ok = await ConfirmDialog.show(
                                  context,
                                  title: '删除 API 配置',
                                  content:
                                      '确定删除配置「${p.name}」吗？删除后需重新填写 API Key。',
                                  confirmLabel: '删除',
                                  destructive: true,
                                );
                                if (!ok || !context.mounted) return;
                                await notifier.deleteProfile(p.id);
                                if (context.mounted) {
                                  AppToast.success(context, '已删除配置「${p.name}」');
                                }
                              }
                            },
                            itemBuilder: (_) => [
                              const PopupMenuItem(
                                value: 'share',
                                child: Text('复制分享链接'),
                              ),
                              if (idx > 0)
                                const PopupMenuItem(value: 'up', child: Text('上移')),
                              if (idx < settings.profiles.length - 1)
                                const PopupMenuItem(value: 'down', child: Text('下移')),
                              if (settings.profiles.length > 1)
                                const PopupMenuItem(
                                  value: 'delete',
                                  child: Text('删除配置', style: TextStyle(color: Colors.redAccent)),
                                ),
                            ],
                          ),
                        ],
                      ),
                      onTap: () {
                        if (!isActive) {
                          notifier.selectProfile(p.id);
                          AppToast.success(context, '已切换至「${p.name}」');
                        }
                      },
                    );
                  },
                ),
              const Divider(height: 16),
              _NavRow(
                icon: Icons.layers_outlined,
                title: str.presetsImportTitle,
                subtitle: 'APIMart · 摸鱼 AI · JuCodex · Gemini · fal.ai',
                onTap: _openPresetsSheet,
              ),
              _NavRow(
                icon: Icons.extension_outlined,
                title: str.isEnglish ? 'Custom HTTP Providers' : '自定义 HTTP 服务商',
                subtitle: settings.customProviders.isEmpty
                    ? '内置 APIMart / sub2api · 支持导入 JSON'
                    : '已导入 ${settings.customProviders.length} 个自定义服务商',
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const CustomProvidersSettingsScreen(),
                  ),
                ),
              ),
              _NavRow(
                icon: Icons.cloud_upload_outlined,
                title: str.imageHostTitle,
                subtitle: settings.imageHost.isConfigured
                    ? '已启用 · ${ImageHostTypes.displayName(settings.imageHost.type)}'
                    : '未启用 · 适配需要图片直链的供应商',
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const ImageHostSettingsScreen(),
                  ),
                ),
              ),
              _NavRow(
                icon: Icons.cloud_sync_outlined,
                title: str.isEnglish ? 'Multi-Device Sync' : '多端同步（云同步 & 局域网）',
                subtitle: settings.cloudSync.isConfigured
                    ? '云同步已启用 (${settings.cloudSync.protocol == CloudSyncProtocol.s3 ? 'S3' : 'WebDAV'}) · 支持局域网直连'
                    : '跨手机/电脑同步画廊与资产库',
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const CloudSyncScreen()),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // 2. 通用、外观与后台（仅放最高频项，即时生效）
          SettingsSectionCard(
            title: str.generalGroup,
            icon: Icons.tune_rounded,
            children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(str.interfaceLanguage),
                trailing: DropdownButton<String>(
                  value: settings.language,
                  underline: const SizedBox.shrink(),
                  items: const [
                    DropdownMenuItem(value: 'auto', child: Text('跟随系统 / Auto')),
                    DropdownMenuItem(value: 'zh', child: Text('简体中文')),
                    DropdownMenuItem(value: 'en', child: Text('English')),
                  ],
                  onChanged: (v) {
                    if (v != null) {
                      notifier.update((s) => s.copyWith(language: v));
                    }
                  },
                ),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(str.interfaceTheme),
                trailing: DropdownButton<ThemeMode>(
                  value: settings.themeMode,
                  underline: const SizedBox.shrink(),
                  items: [
                    DropdownMenuItem(
                      value: ThemeMode.dark,
                      child: Text(str.isEnglish ? 'Dark' : '深色'),
                    ),
                    DropdownMenuItem(
                      value: ThemeMode.light,
                      child: Text(str.isEnglish ? 'Light' : '浅色'),
                    ),
                    DropdownMenuItem(
                      value: ThemeMode.system,
                      child: Text(str.isEnglish ? 'System' : '跟随系统'),
                    ),
                  ],
                  onChanged: (v) {
                    if (v != null) {
                      notifier.update((s) => s.copyWith(themeMode: v));
                    }
                  },
                ),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  GallerySaverService.isDesktop
                      ? '生成完成自动保存到图片文件夹'
                      : '生成完成自动保存到系统相册',
                ),
                subtitle: const Text('Pictures/AIDrawPlayground'),
                value: settings.autoSaveToGallery,
                onChanged: (v) =>
                    notifier.update((s) => s.copyWith(autoSaveToGallery: v)),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  GallerySaverService.isDesktop ? '后台任务完成桌面通知' : '后台任务汇总通知',
                ),
                value: notificationsEnabled,
                onChanged: (enabled) async {
                  if (enabled) {
                    await ref.read(notificationServiceProvider).requestPermission();
                  }
                  await notifier.update(
                    (s) => s.copyWith(
                      notificationPolicy: enabled
                          ? NotificationPolicy.backgroundOnly
                          : NotificationPolicy.off,
                    ),
                  );
                  await _refreshDiagnostics();
                },
              ),
              if (!GallerySaverService.isDesktop) ...[
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('绘图时启用 Android 前台服务保活'),
                  subtitle: const Text('切到后台时防止息屏断联'),
                  value: settings.enableForegroundKeepAlive,
                  onChanged: (v) async {
                    await notifier.update(
                      (s) => s.copyWith(enableForegroundKeepAlive: v),
                    );
                    await _refreshDiagnostics();
                  },
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('绘图时保持屏幕常亮'),
                  value: settings.keepScreenAwakeWhileDrawing,
                  onChanged: (v) => notifier.update(
                    (s) => s.copyWith(keepScreenAwakeWhileDrawing: v),
                  ),
                ),
                if (diag != null && diag.isAndroid)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Wrap(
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
                      ],
                    ),
                  ),
              ],
            ],
          ),
          const SizedBox(height: 12),

          // 3. 绘图与进阶（所有低频/复杂配置收口至独立聚焦子页）
          SettingsSectionCard(
            title: str.creationGroup,
            icon: Icons.auto_awesome_outlined,
            children: [
              _NavRow(
                icon: Icons.autorenew_rounded,
                title: str.creationSettingsTitle,
                subtitle: _creationSummary(settings, str),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const CreationSettingsScreen()),
                ),
              ),
              _NavRow(
                icon: Icons.tag_rounded,
                title: str.tagAutocompleteTitle,
                subtitle: settings.tagAutocomplete.enabled
                    ? (str.isEnglish ? 'Enabled · Danbooru & custom CSV' : '已开启 · Danbooru 词库与中文翻译')
                    : (str.isEnglish ? 'Disabled' : '已关闭'),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const TagAutocompleteSettingsScreen(),
                  ),
                ),
              ),
              _NavRow(
                icon: Icons.smart_toy_outlined,
                title: str.agentSettingsTitle,
                subtitle: _agentModeSummary(settings),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const AgentSettingsScreen()),
                ),
              ),
              _NavRow(
                icon: Icons.storage_outlined,
                title: str.localDataSection,
                subtitle: storageSubtitle,
                onTap: () async {
                  await Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const DataManagementScreen()),
                  );
                  if (mounted) _refreshStorageStats();
                },
              ),
            ],
          ),
          const SizedBox(height: 12),

          // 4. 关于与更新
          SettingsSectionCard(
            title: str.aboutSection,
            icon: Icons.info_outline_rounded,
            children: [
              Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: Image.asset(
                      'assets/icon/app_icon.png',
                      width: 48,
                      height: 48,
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => Container(
                        width: 48,
                        height: 48,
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
                          style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700),
                        ),
                        SizedBox(height: 2),
                        Text(
                          'v${AppUpdateService.currentVersion} · Android & Windows AI 绘画客户端',
                          style: TextStyle(fontSize: 12, color: Colors.grey),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(str.autoCheckUpdate),
                value: settings.autoCheckUpdate,
                onChanged: (v) =>
                    notifier.update((s) => s.copyWith(autoCheckUpdate: v)),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.system_update_outlined),
                title: Text(str.checkUpdate),
                subtitle: const Text('GitHub Releases 最新版（Android / Windows）'),
                trailing: _checkingUpdate
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.chevron_right_rounded),
                onTap: _checkingUpdate ? null : _checkUpdatesNow,
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.code_rounded),
                title: const Text('CookSleep / gpt_image_playground'),
                subtitle: const Text('MIT License · 参考项目与协议设计来源'),
                trailing: const Icon(Icons.open_in_new_rounded, size: 16),
                onTap: () => launchUrl(
                  Uri.parse('https://github.com/CookSleep/gpt_image_playground'),
                  mode: LaunchMode.externalApplication,
                ),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.article_outlined),
                title: const Text('第三方开源组件许可'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => showLicensePage(
                  context: context,
                  applicationName: 'AI Draw Playground',
                  applicationVersion: AppUpdateService.currentVersion,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _NavRow extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  const _NavRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Icon(icon, size: 19),
      ),
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
      subtitle: Text(
        subtitle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 12),
      ),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: onTap,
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
  late TextEditingController _descCtrl;
  late TextEditingController _baseUrlCtrl;
  late TextEditingController _apiKeyCtrl;
  late TextEditingController _modelCtrl;
  late TextEditingController _timeoutCtrl;
  late TextEditingController _imageGenModelCtrl;
  late TextEditingController _svgModelCtrl;
  late String _provider;
  late ApiMode _apiMode;
  String? _reasoningEffort;
  String? _svgReasoningEffort;
  late String _transparentMethod;
  late bool _codexCli;
  late bool _streamImages;
  late int _streamPartialImages;
  late bool _b64Json;
  late bool _showInModelList;
  bool _obscureKey = true;
  bool _fetchingModels = false;

  @override
  void initState() {
    super.initState();
    final p = widget.initial;
    _nameCtrl = TextEditingController(text: p.name);
    _descCtrl = TextEditingController(text: p.description ?? '');
    _baseUrlCtrl = TextEditingController(text: p.baseUrl);
    _apiKeyCtrl = TextEditingController(text: p.apiKey);
    _modelCtrl = TextEditingController(text: p.model);
    _timeoutCtrl = TextEditingController(text: '${p.timeout}');
    _imageGenModelCtrl = TextEditingController(text: p.imageGenerationModel ?? '');
    _svgModelCtrl = TextEditingController(text: p.svgModel ?? '');
    _provider = p.provider;
    _apiMode = p.apiMode;
    _reasoningEffort = p.reasoningEffort;
    _svgReasoningEffort = p.svgReasoningEffort;
    _transparentMethod = p.transparentBackgroundMethod;
    _codexCli = p.codexCli;
    _streamImages = p.streamImages;
    _streamPartialImages = p.streamPartialImages;
    _b64Json = p.responseFormatB64Json;
    _showInModelList = p.showInModelList;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _descCtrl.dispose();
    _baseUrlCtrl.dispose();
    _apiKeyCtrl.dispose();
    _modelCtrl.dispose();
    _timeoutCtrl.dispose();
    _imageGenModelCtrl.dispose();
    _svgModelCtrl.dispose();
    super.dispose();
  }

  ApiProfile _buildDraft() {
    final imgGen = _imageGenModelCtrl.text.trim();
    final svgM = _svgModelCtrl.text.trim();
    final desc = _descCtrl.text.trim();
    return widget.initial.copyWith(
      name: _nameCtrl.text.trim().isEmpty ? '未命名配置' : _nameCtrl.text.trim(),
      description: desc.isEmpty ? null : desc,
      clearDescription: desc.isEmpty,
      provider: _provider,
      baseUrl: _baseUrlCtrl.text.trim(),
      apiKey: _apiKeyCtrl.text.trim(),
      model: _modelCtrl.text.trim(),
      timeout: int.tryParse(_timeoutCtrl.text.trim()) ?? 600,
      apiMode: _apiMode,
      reasoningEffort: _reasoningEffort,
      codexCli: _codexCli,
      imageGenerationModel: imgGen.isEmpty ? null : imgGen,
      svgModel: svgM.isEmpty ? null : svgM,
      svgReasoningEffort: _svgReasoningEffort,
      transparentBackgroundMethod: _transparentMethod,
      streamImages: _streamImages,
      streamPartialImages: _streamPartialImages,
      responseFormatB64Json: _b64Json,
      showInModelList: _showInModelList,
    );
  }

  bool _hasUnsavedChanges() {
    final init = widget.initial;
    final draft = _buildDraft();
    return draft.name != (init.name.trim().isEmpty ? '未命名配置' : init.name.trim()) ||
        (draft.description ?? '') != (init.description ?? '').trim() ||
        draft.provider != init.provider ||
        draft.baseUrl != init.baseUrl.trim() ||
        draft.apiKey != init.apiKey.trim() ||
        draft.model != init.model.trim() ||
        draft.timeout != init.timeout ||
        draft.apiMode != init.apiMode ||
        draft.reasoningEffort != init.reasoningEffort ||
        draft.codexCli != init.codexCli ||
        draft.imageGenerationModel != init.imageGenerationModel ||
        draft.svgModel != init.svgModel ||
        draft.svgReasoningEffort != init.svgReasoningEffort ||
        draft.transparentBackgroundMethod != init.transparentBackgroundMethod ||
        draft.streamImages != init.streamImages ||
        draft.streamPartialImages != init.streamPartialImages ||
        draft.responseFormatB64Json != init.responseFormatB64Json ||
        draft.showInModelList != init.showInModelList;
  }

  Future<void> _handleBackWithUnsavedCheck() async {
    final action = await ConfirmDialog.showUnsavedChanges(
      context,
      title: '保存 API 配置？',
      content: '当前 API 配置尚未保存，离开前是否保存？',
    );
    if (!mounted) return;
    if (action == UnsavedAction.save) {
      Navigator.of(context).pop(_buildDraft());
    } else if (action == UnsavedAction.discard) {
      Navigator.of(context).pop();
    }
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
        AppToast.info(context, '未拉取到可用模型');
        return;
      }
      final selected = Set<String>.from(_buildDraft().modelList);
      final customDef = ref.read(settingsProvider).customProviderById(_provider);
      final partitioned = ModelSupport.partitionModels(
        provider: _provider,
        models: models,
        customProvider: customDef,
      );
      var query = '';
      await showModalBottomSheet(
        context: context,
        isScrollControlled: true,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setModal) {
            final kw = query.trim().toLowerCase();
            final sup = kw.isEmpty
                ? partitioned.supported
                : partitioned.supported
                    .where((m) => m.toLowerCase().contains(kw))
                    .toList();
            final unsup = kw.isEmpty
                ? partitioned.unsupported
                : partitioned.unsupported
                    .where((e) => e.model.toLowerCase().contains(kw))
                    .toList();
            return SafeArea(
              child: DraggableScrollableSheet(
                expand: false,
                initialChildSize: 0.75,
                maxChildSize: 0.92,
                builder: (_, sc) => Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
                      child: Row(
                        children: [
                          Text(
                            '已拉取 ${models.length} 个模型（支持 ${partitioned.supported.length}）',
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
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
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                      child: TextField(
                        onChanged: (v) => setModal(() => query = v),
                        decoration: const InputDecoration(
                          hintText: '搜索模型 ID…',
                          prefixIcon: Icon(Icons.search_rounded, size: 18),
                          isDense: true,
                        ),
                      ),
                    ),
                    Expanded(
                      child: ListView(
                        controller: sc,
                        children: [
                          for (final m in sup)
                            CheckboxListTile(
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
                            ),
                          if (unsup.isNotEmpty) ...[
                            Padding(
                              padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
                              child: Text(
                                '不兼容或过旧模型 (${unsup.length})',
                                style: Theme.of(ctx).textTheme.labelSmall?.copyWith(
                                      color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                                    ),
                              ),
                            ),
                            for (final item in unsup)
                              CheckboxListTile(
                                dense: true,
                                title: Text(
                                  item.model,
                                  style: TextStyle(
                                    color: Theme.of(ctx)
                                        .colorScheme
                                        .onSurfaceVariant
                                        .withValues(alpha: 0.7),
                                  ),
                                ),
                                subtitle: Text(
                                  item.reason,
                                  style: const TextStyle(fontSize: 11),
                                ),
                                value: selected.contains(item.model),
                                onChanged: (v) {
                                  setModal(() {
                                    if (v == true) {
                                      selected.add(item.model);
                                    } else {
                                      selected.remove(item.model);
                                    }
                                  });
                                },
                              ),
                          ],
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
    } catch (e) {
      if (mounted) {
        AppToast.error(context, '拉取模型失败：$e');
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

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_hasUnsavedChanges()) {
          _handleBackWithUnsavedCheck();
        } else {
          Navigator.of(context).pop();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('编辑 API 配置'),
          actions: [
            FilledButton(
              onPressed: () => Navigator.of(context).pop(_buildDraft()),
              child: const Text('保存', maxLines: 1, softWrap: false),
            ),
            const SizedBox(width: 12),
          ],
        ),
        body: SettingsPageBody(
          children: [
            TextField(
              controller: _nameCtrl,
              decoration: const InputDecoration(labelText: '配置名称'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _descCtrl,
              maxLines: 2,
              decoration: const InputDecoration(
                labelText: '配置说明（可选，支持 Markdown）',
                hintText: '可填写中转站备注、费用说明或文档链接',
              ),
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
              title: const Text('在首页模型列表中展示此配置'),
              value: _showInModelList,
              onChanged: (v) => setState(() => _showInModelList = v),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('启用流式生图预览 (SSE)'),
              subtitle: const Text('支持 OpenAI 与 Google Gemini 实时展示中间生成图'),
              value: _streamImages,
              onChanged: (v) => setState(() => _streamImages = v),
            ),
            if (_streamImages)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('流式中间预览图数量 (partial_images)'),
                trailing: DropdownButton<int>(
                  value: _streamPartialImages,
                  underline: const SizedBox.shrink(),
                  items: const [
                    DropdownMenuItem(value: 1, child: Text('1 张')),
                    DropdownMenuItem(value: 2, child: Text('2 张')),
                    DropdownMenuItem(value: 3, child: Text('3 张')),
                  ],
                  onChanged: (v) {
                    if (v != null) setState(() => _streamPartialImages = v);
                  },
                ),
              ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('请求返回 Base64 (b64_json)'),
              subtitle: const Text('适用于返回临时外链容易过期的中转服务商'),
              value: _b64Json,
              onChanged: (v) => setState(() => _b64Json = v),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('透明背景实现方式'),
              subtitle: const Text('原生 API 或本地色差泛洪去底后处理'),
              trailing: DropdownButton<String>(
                value: _transparentMethod,
                underline: const SizedBox.shrink(),
                items: const [
                  DropdownMenuItem(value: 'api', child: Text('API 原生')),
                  DropdownMenuItem(value: 'local', child: Text('本地去底')),
                ],
                onChanged: (v) {
                  if (v != null) setState(() => _transparentMethod = v);
                },
              ),
            ),
            const SizedBox(height: 8),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text('高级接口字段（Responses / 推理强度 / SVG）',
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
              children: [
                const SizedBox(height: 6),
                if (_provider == BuiltInProviders.openai ||
                    _provider == BuiltInProviders.newApi)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Codex CLI / 中转兼容模式'),
                    subtitle: const Text('Responses 模式改用 tool_choice: auto，兼容部分不支持 required 的中转接口'),
                    value: _codexCli,
                    onChanged: (v) => setState(() => _codexCli = v),
                  ),
                if (_apiMode == ApiMode.responses) ...[
                  TextField(
                    controller: _imageGenModelCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Responses 图像生成工具模型 (可选)',
                      hintText: '如 gpt-image-2.6-sunburst',
                    ),
                  ),
                  const SizedBox(height: 10),
                ],
                DropdownButtonFormField<String?>(
                  initialValue: const [
                    null,
                    'none',
                    'minimal',
                    'low',
                    'medium',
                    'high',
                    'xhigh',
                    'max',
                  ].contains(_reasoningEffort)
                      ? _reasoningEffort
                      : null,
                  decoration: const InputDecoration(labelText: '推理强度 (reasoningEffort)'),
                  items: const [
                    DropdownMenuItem<String?>(value: null, child: Text('模型默认')),
                    DropdownMenuItem<String?>(value: 'none', child: Text('none')),
                    DropdownMenuItem<String?>(value: 'minimal', child: Text('minimal')),
                    DropdownMenuItem<String?>(value: 'low', child: Text('low')),
                    DropdownMenuItem<String?>(value: 'medium', child: Text('medium')),
                    DropdownMenuItem<String?>(value: 'high', child: Text('high')),
                    DropdownMenuItem<String?>(value: 'xhigh', child: Text('xhigh')),
                    DropdownMenuItem<String?>(value: 'max', child: Text('max')),
                  ],
                  onChanged: (v) => setState(() => _reasoningEffort = v),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _svgModelCtrl,
                  decoration: const InputDecoration(
                    labelText: 'SVG 编写模型（可选）',
                    hintText: '留空使用接口默认值',
                  ),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String?>(
                  initialValue: const [
                    null,
                    'none',
                    'minimal',
                    'low',
                    'medium',
                    'high',
                    'xhigh',
                    'max',
                  ].contains(_svgReasoningEffort)
                      ? _svgReasoningEffort
                      : null,
                  decoration: const InputDecoration(labelText: 'SVG 推理强度 (可选)'),
                  items: const [
                    DropdownMenuItem<String?>(value: null, child: Text('模型默认')),
                    DropdownMenuItem<String?>(value: 'none', child: Text('none')),
                    DropdownMenuItem<String?>(value: 'minimal', child: Text('minimal')),
                    DropdownMenuItem<String?>(value: 'low', child: Text('low')),
                    DropdownMenuItem<String?>(value: 'medium', child: Text('medium')),
                    DropdownMenuItem<String?>(value: 'high', child: Text('high')),
                    DropdownMenuItem<String?>(value: 'xhigh', child: Text('xhigh')),
                    DropdownMenuItem<String?>(value: 'max', child: Text('max')),
                  ],
                  onChanged: (v) => setState(() => _svgReasoningEffort = v),
                ),
                const SizedBox(height: 12),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
