import 'dart:convert';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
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
import '../../domain/tag_autocomplete_engine.dart';
import '../../models/api_profile.dart';
import '../../models/app_settings.dart';
import '../../models/cloud_sync_config.dart';
import '../../models/image_host_config.dart';
import '../../providers_api/provider_registry.dart';
import '../../services/background_keepalive_service.dart';
import '../../services/gallery_saver_service.dart';
import '../../state/agent_controller.dart';
import '../../state/services_provider.dart';
import '../../state/tasks_controller.dart';
import '../theme/app_theme.dart';
import '../widgets/app_toast.dart';
import '../widgets/confirm_dialog.dart';
import 'cloud_sync_screen.dart';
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

  // 本地设置草稿：修改开关/偏好后需点击顶部「保存」确认落盘，防止误改且给予清晰确认感
  late bool _enableKeepAlive;
  late bool _keepScreenAwake;
  late bool _notificationsEnabled;
  late bool _autoSaveToGallery;
  late ThemeMode _themeMode;
  late String _language;
  late bool _clearInputAfterSubmit;
  late bool _persistInputOnRestart;
  late ReferenceImageEditAction _referenceImageEditAction;
  late bool _reuseTaskApiProfileTemporarily;
  late bool _alwaysShowRetryButton;
  late bool _allowPromptRewrite;
  late bool _imagePromptHints;
  late RetryMode _retryMode;
  late bool _saveTasksToActiveFavoriteCollection;
  late bool _autoCheckUpdate;
  late bool _batchPromptEnabled;
  late bool _batchConcurrent;
  late bool _batchConcurrencyLimited;
  late int _batchConcurrency;
  late AgentApiConfigMode _agentApiConfigMode;
  String? _agentTextProfileId;
  String? _agentImageProfileId;
  late int _agentMaxToolRounds;
  late TagAutocompleteOptions _tagAutocomplete;
  late String _activeProfileId;
  bool _checkingUpdate = false;

  // 本地存储统计与选择性数据操作
  ({int imageCount, int imageBytes, int dbBytes})? _storageStats;
  bool _loadingStorage = false;
  bool _exportConfig = true;
  bool _exportTasks = true;
  bool _importConfig = true;
  bool _importTasks = true;
  bool _clearConfig = false;
  bool _clearTasks = true;

  @override
  void initState() {
    super.initState();
    _syncDraftFromSettings(ref.read(settingsProvider));
    _refreshDiagnostics();
    _refreshStorageStats();
    if (widget.autoOpenPresets) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _openPresetsSheet();
      });
    }
  }

  Future<void> _refreshStorageStats() async {
    setState(() => _loadingStorage = true);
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
    } catch (_) {
    } finally {
      if (mounted) setState(() => _loadingStorage = false);
    }
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / 1024 / 1024).toStringAsFixed(2)} MB';
    }
    return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
  }

  void _syncDraftFromSettings(AppSettings s) {
    _enableKeepAlive = s.enableForegroundKeepAlive;
    _keepScreenAwake = s.keepScreenAwakeWhileDrawing;
    _notificationsEnabled = s.notificationPolicy != NotificationPolicy.off;
    _autoSaveToGallery = s.autoSaveToGallery;
    _themeMode = s.themeMode;
    _language = s.language;
    _clearInputAfterSubmit = s.clearInputAfterSubmit;
    _persistInputOnRestart = s.persistInputOnRestart;
    _referenceImageEditAction = s.referenceImageEditAction;
    _reuseTaskApiProfileTemporarily = s.reuseTaskApiProfileTemporarily;
    _alwaysShowRetryButton = s.alwaysShowRetryButton;
    _allowPromptRewrite = s.allowPromptRewrite;
    _imagePromptHints = s.imagePromptHints;
    _retryMode = s.retryMode;
    _saveTasksToActiveFavoriteCollection = s.saveTasksToActiveFavoriteCollection;
    _autoCheckUpdate = s.autoCheckUpdate;
    _batchPromptEnabled = s.batchPromptEnabled;
    _batchConcurrent = s.batchConcurrent;
    _batchConcurrencyLimited = s.batchConcurrencyLimited;
    _batchConcurrency = s.batchConcurrency;
    _agentApiConfigMode = s.agentApiConfigMode;
    _agentTextProfileId = s.agentTextProfileId;
    _agentImageProfileId = s.agentImageProfileId;
    _agentMaxToolRounds = s.agentMaxToolRounds;
    _tagAutocomplete = s.tagAutocomplete;
    _activeProfileId = s.activeProfileId;
  }

  bool _hasUnsavedChanges(AppSettings s) {
    final resolvedActive = s.profiles.any((p) => p.id == _activeProfileId)
        ? _activeProfileId
        : s.activeProfileId;
    final resolvedAgentText =
        (_agentTextProfileId != null && s.profiles.any((p) => p.id == _agentTextProfileId))
            ? _agentTextProfileId
            : null;
    final resolvedAgentImg =
        (_agentImageProfileId != null && s.profiles.any((p) => p.id == _agentImageProfileId))
            ? _agentImageProfileId
            : null;
    return _enableKeepAlive != s.enableForegroundKeepAlive ||
        _keepScreenAwake != s.keepScreenAwakeWhileDrawing ||
        _notificationsEnabled != (s.notificationPolicy != NotificationPolicy.off) ||
        _autoSaveToGallery != s.autoSaveToGallery ||
        _themeMode != s.themeMode ||
        _language != s.language ||
        _clearInputAfterSubmit != s.clearInputAfterSubmit ||
        _persistInputOnRestart != s.persistInputOnRestart ||
        _referenceImageEditAction != s.referenceImageEditAction ||
        _reuseTaskApiProfileTemporarily != s.reuseTaskApiProfileTemporarily ||
        _alwaysShowRetryButton != s.alwaysShowRetryButton ||
        _allowPromptRewrite != s.allowPromptRewrite ||
        _imagePromptHints != s.imagePromptHints ||
        _retryMode != s.retryMode ||
        _saveTasksToActiveFavoriteCollection != s.saveTasksToActiveFavoriteCollection ||
        _autoCheckUpdate != s.autoCheckUpdate ||
        _batchPromptEnabled != s.batchPromptEnabled ||
        _batchConcurrent != s.batchConcurrent ||
        _batchConcurrencyLimited != s.batchConcurrencyLimited ||
        _batchConcurrency != s.batchConcurrency ||
        _agentApiConfigMode != s.agentApiConfigMode ||
        resolvedAgentText != s.agentTextProfileId ||
        resolvedAgentImg != s.agentImageProfileId ||
        _agentMaxToolRounds != s.agentMaxToolRounds ||
        _tagAutocomplete.enabled != s.tagAutocomplete.enabled ||
        _tagAutocomplete.replaceUnderscores != s.tagAutocomplete.replaceUnderscores ||
        _tagAutocomplete.appendComma != s.tagAutocomplete.appendComma ||
        _tagAutocomplete.escapeParentheses != s.tagAutocomplete.escapeParentheses ||
        _tagAutocomplete.searchByAlias != s.tagAutocomplete.searchByAlias ||
        _tagAutocomplete.searchByTranslation != s.tagAutocomplete.searchByTranslation ||
        _tagAutocomplete.frequencySort != s.tagAutocomplete.frequencySort ||
        _tagAutocomplete.maxResults != s.tagAutocomplete.maxResults ||
        resolvedActive != s.activeProfileId;
  }

  Future<void> _saveSettings({bool popAfter = true}) async {
    final current = ref.read(settingsProvider);
    if (_notificationsEnabled && current.notificationPolicy == NotificationPolicy.off) {
      await ref.read(notificationServiceProvider).requestPermission();
    }
    final resolvedActive = current.profiles.any((p) => p.id == _activeProfileId)
        ? _activeProfileId
        : current.activeProfileId;
    final resolvedAgentText = (_agentTextProfileId != null &&
            current.profiles.any((p) => p.id == _agentTextProfileId))
        ? _agentTextProfileId
        : null;
    final resolvedAgentImg = (_agentImageProfileId != null &&
            current.profiles.any((p) => p.id == _agentImageProfileId))
        ? _agentImageProfileId
        : null;

    await ref.read(settingsProvider.notifier).updateSettings(
          current.copyWith(
            activeProfileId: resolvedActive,
            enableForegroundKeepAlive: _enableKeepAlive,
            keepScreenAwakeWhileDrawing: _keepScreenAwake,
            notificationPolicy: _notificationsEnabled
                ? NotificationPolicy.backgroundOnly
                : NotificationPolicy.off,
            autoSaveToGallery: _autoSaveToGallery,
            themeMode: _themeMode,
            language: _language,
            clearInputAfterSubmit: _clearInputAfterSubmit,
            persistInputOnRestart: _persistInputOnRestart,
            referenceImageEditAction: _referenceImageEditAction,
            reuseTaskApiProfileTemporarily: _reuseTaskApiProfileTemporarily,
            alwaysShowRetryButton: _alwaysShowRetryButton,
            allowPromptRewrite: _allowPromptRewrite,
            imagePromptHints: _imagePromptHints,
            retryMode: _retryMode,
            saveTasksToActiveFavoriteCollection: _saveTasksToActiveFavoriteCollection,
            autoCheckUpdate: _autoCheckUpdate,
            batchPromptEnabled: _batchPromptEnabled,
            batchConcurrent: _batchConcurrent,
            batchConcurrencyLimited: _batchConcurrencyLimited,
            batchConcurrency: _batchConcurrency,
            agentApiConfigMode: _agentApiConfigMode,
            agentTextProfileId: resolvedAgentText,
            clearAgentTextProfile: resolvedAgentText == null,
            agentImageProfileId: resolvedAgentImg,
            clearAgentImageProfile: resolvedAgentImg == null,
            agentMaxToolRounds: _agentMaxToolRounds,
            tagAutocomplete: _tagAutocomplete,
          ),
        );
    await _refreshDiagnostics();
    if (!mounted) return;
    AppToast.success(context, AppStrings.of(context, _language).settingsSaved);
    if (popAfter) {
      Navigator.of(context).pop();
    }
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
        final p = parsed.profiles[i];
        await ref.read(settingsProvider.notifier).upsertProfile(p, makeActive: i == 0);
        if (i == 0 && mounted) setState(() => _activeProfileId = p.id);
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
        AppToast.success(context, '当前已是最新版本 (v1.7.1)');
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

  Future<void> _handleBackWithUnsavedCheck() async {
    final action = await ConfirmDialog.showUnsavedChanges(
      context,
      title: '保存设置更改？',
      content: '当前设置已修改但尚未保存，是否保存后再退出？',
    );
    if (!mounted) return;
    if (action == UnsavedAction.save) {
      await _saveSettings(popAfter: true);
    } else if (action == UnsavedAction.discard) {
      Navigator.of(context).pop();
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
      final makeActive = existing == null || isNewFromPreset;
      await ref.read(settingsProvider.notifier).upsertProfile(
            result,
            makeActive: makeActive,
          );
      if (makeActive && mounted) {
        setState(() => _activeProfileId = result.id);
      }
      if (mounted) {
        AppToast.success(context, 'API 配置已保存');
      }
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
            onPressed: () {
              Clipboard.setData(
                const ClipboardData(text: ConfigLinkParser.customProviderLlmPrompt),
              );
              AppToast.success(ctx, '已复制 AI 生成提示词，粘贴给任意大模型即可生成 JSON');
            },
            child: const Text('复制 AI 提示词', maxLines: 1, softWrap: false),
          ),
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
                if (ctx.mounted) {
                  AppToast.success(ctx, '自定义服务商已保存');
                  Navigator.of(ctx).pop();
                }
              } catch (e) {
                if (ctx.mounted) {
                  AppToast.error(ctx, 'JSON 格式错误：$e');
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
    if (!_exportConfig && !_exportTasks) {
      AppToast.info(context, '请至少勾选一项要导出的数据');
      return;
    }
    try {
      final zip = await ref.read(backupServiceProvider).exportFullBackupZip(
            includeConfig: _exportConfig,
            includeTasks: _exportTasks,
          );
      final savedPath = await GallerySaverService.exportFile(
        zip,
        shareText: 'AI Draw Playground 本地备份',
      );
      if (mounted && GallerySaverService.isDesktop && savedPath != null) {
        AppToast.success(
          context,
          '本地备份已导出',
          actionLabel: '打开文件夹',
          onAction: () => GallerySaverService.revealInFileManager(savedPath),
        );
      }
    } catch (e) {
      if (mounted) {
        AppToast.error(context, '导出失败：$e');
      }
    }
  }

  Future<void> _importBackup() async {
    if (!_importConfig && !_importTasks) {
      AppToast.info(context, '请至少勾选一项要导入的数据');
      return;
    }
    try {
      final picked = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: const ['zip', 'json'],
      );
      if (picked?.path == null) return;
      if (!mounted) return;
      final fileName = picked!.name;
      final confirmed = await ConfirmDialog.show(
        context,
        title: '导入本地备份',
        content: '确定导入「$fileName」吗？将按勾选项合并其中的数据。',
        confirmLabel: '开始导入',
      );
      if (!confirmed) return;
      final summary = await ref.read(backupServiceProvider).importBackupFile(
            File(picked.path!),
            importConfig: _importConfig,
            importTasks: _importTasks,
          );
      await ref.read(settingsProvider.notifier).load();
      if (mounted) {
        setState(() => _syncDraftFromSettings(ref.read(settingsProvider)));
      }
      await ref.read(tasksProvider.notifier).loadAndRecover();
      await ref.read(agentProvider.notifier).load();
      await _refreshStorageStats();
      if (mounted) {
        AppToast.success(
          context,
          '导入完成：${summary.importedTasks} 个任务、${summary.importedProfiles} 个配置、${summary.importedImages} 张图片',
        );
      }
    } catch (e) {
      if (mounted) {
        AppToast.error(context, '导入失败：$e');
      }
    }
  }

  Future<void> _clearLocalData() async {
    if (!_clearConfig && !_clearTasks) {
      AppToast.info(context, '请至少勾选一项要清空的数据');
      return;
    }
    final parts = [
      if (_clearConfig) 'API 配置与偏好设置',
      if (_clearTasks) '全部任务记录、收藏夹、Agent 对话及本地图片',
    ];
    final ok = await ConfirmDialog.show(
      context,
      title: '清空本机数据',
      content: '确定永久清空本机的${parts.join('与')}吗？此操作无法撤销。',
      confirmLabel: '确认清空',
      destructive: true,
    );
    if (!ok || !mounted) return;
    await ref.read(tasksProvider.notifier).clearLocalData(
          clearConfig: _clearConfig,
          clearTasks: _clearTasks,
        );
    if (_clearTasks) {
      await ref.read(agentProvider.notifier).load();
    }
    if (_clearConfig && mounted) {
      setState(() => _syncDraftFromSettings(ref.read(settingsProvider)));
    }
    await _refreshStorageStats();
    if (mounted) {
      AppToast.success(context, '已清空所选本机数据');
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final theme = Theme.of(context);
    final diag = _diagnostics;
    final hasUnsaved = _hasUnsavedChanges(settings);
    final resolvedActiveProfileId = settings.profiles.any((p) => p.id == _activeProfileId)
        ? _activeProfileId
        : settings.activeProfileId;
    final resolvedAgentTextProfileId = (_agentTextProfileId != null &&
            settings.profiles.any((p) => p.id == _agentTextProfileId))
        ? _agentTextProfileId
        : null;
    final resolvedAgentImageProfileId = (_agentImageProfileId != null &&
            settings.profiles.any((p) => p.id == _agentImageProfileId))
        ? _agentImageProfileId
        : null;
    final str = AppStrings.of(context, _language);

    return PopScope(
      canPop: !hasUnsaved,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          _handleBackWithUnsavedCheck();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(str.settings),
              if (hasUnsaved) ...[
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: theme.dividerColor),
                  ),
                  child: Text(
                    str.unsaved,
                    style: theme.textTheme.labelSmall?.copyWith(fontSize: 10.5),
                  ),
                ),
              ],
            ],
          ),
          actions: [
            FilledButton(
              onPressed: () => _saveSettings(popAfter: true),
              child: Text(str.save, maxLines: 1, softWrap: false),
            ),
            const SizedBox(width: 12),
          ],
        ),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 880),
            child: ListView(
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
              title: Text(
                str.presetsImportTitle,
                style: const TextStyle(fontWeight: FontWeight.w700),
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

          // 1. 后台保活与通知（桌面端自动隐藏 Android 专属保活项）
          _SectionCard(
            title: GallerySaverService.isDesktop
                ? '后台运行、通知与自动保存'
                : str.androidKeepAliveSection,
            icon: Icons.shield_outlined,
            children: [
              if (GallerySaverService.isDesktop)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    '当前运行在桌面端：窗口最小化时可稳定后台生图，并在完成后发送系统通知。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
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
              if (!GallerySaverService.isDesktop) ...[
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('绘图时启用 Android 前台服务保活'),
                  subtitle: const Text('切到后台时自动启用前台服务并合并为单条顶部进度通知，防止息屏断联'),
                  value: _enableKeepAlive,
                  onChanged: (v) => setState(() => _enableKeepAlive = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('绘图时保持屏幕常亮'),
                  value: _keepScreenAwake,
                  onChanged: (v) => setState(() => _keepScreenAwake = v),
                ),
              ],
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  GallerySaverService.isDesktop ? '后台任务完成桌面通知' : '后台任务汇总通知',
                ),
                subtitle: Text(
                  GallerySaverService.isDesktop
                      ? '最小化或切出窗口后，生成完成时发送系统桌面通知'
                      : '切到后台时仅用单条通知汇总进行中与已完成数量；在应用内不显示，进入应用自动清理',
                ),
                value: _notificationsEnabled,
                onChanged: (enabled) => setState(() => _notificationsEnabled = enabled),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  GallerySaverService.isDesktop
                      ? '生成完成自动保存到图片文件夹'
                      : '生成完成自动保存到系统相册',
                ),
                subtitle: const Text('保存到 Pictures/AIDrawPlayground'),
                value: _autoSaveToGallery,
                onChanged: (v) => setState(() => _autoSaveToGallery = v),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // 2. 我的 API 配置列表
          _SectionCard(
            title: str.myProfilesSection,
            icon: Icons.api_rounded,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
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
                  label: const Text('手动新增', maxLines: 1, softWrap: false),
                ),
              ],
            ),
            children: [
              for (var idx = 0; idx < settings.profiles.length; idx++) ...[
                Builder(
                  builder: (_) {
                    final p = settings.profiles[idx];
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          color: AppTheme.providerColor(p.provider).withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(10),
                          border: p.id == resolvedActiveProfileId
                              ? Border.all(
                                  color: AppTheme.providerColor(p.provider),
                                  width: 1.5,
                                )
                              : null,
                        ),
                        child: Icon(
                          p.id == resolvedActiveProfileId
                              ? Icons.check_rounded
                              : Icons.hub_outlined,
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
                              padding: const EdgeInsets.only(top: 4),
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
                                await ref
                                    .read(settingsProvider.notifier)
                                    .moveProfile(idx, idx - 1);
                              } else if (action == 'down') {
                                await ref
                                    .read(settingsProvider.notifier)
                                    .moveProfile(idx, idx + 1);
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
                                await ref
                                    .read(settingsProvider.notifier)
                                    .deleteProfile(p.id);
                                if (context.mounted) {
                                  setState(() {
                                    if (_activeProfileId == p.id) {
                                      _activeProfileId = ref
                                          .read(settingsProvider)
                                          .activeProfileId;
                                    }
                                  });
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
                      onTap: () => setState(() => _activeProfileId = p.id),
                    );
                  },
                ),
              ],
            ],
          ),
          const SizedBox(height: 12),

          // 3. 自定义 HTTP 服务商
          _SectionCard(
            title: str.customProvidersSection,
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
                          onPressed: () async {
                            final ok = await ConfirmDialog.show(
                              context,
                              title: '删除自定义服务商',
                              content: '确定删除自定义服务商「${cp.name}」吗？',
                              confirmLabel: '删除',
                              destructive: true,
                            );
                            if (!ok || !context.mounted) return;
                            await ref
                                .read(settingsProvider.notifier)
                                .deleteCustomProvider(cp.id);
                            if (context.mounted) {
                              AppToast.success(context, '已删除自定义服务商');
                            }
                          },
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
              title: Text(
                str.imageHostTitle,
                style: const TextStyle(fontWeight: FontWeight.w600),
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

          // 3.6 多设备增量云同步（S3 / WebDAV）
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
                child: const Icon(Icons.cloud_sync_outlined, size: 20),
              ),
              title: Text(
                str.isEnglish ? 'Multi-Device Sync' : '多端同步（云同步 & 局域网直连）',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              subtitle: Text(
                settings.cloudSync.isConfigured
                    ? '云同步已启用 (${settings.cloudSync.protocol == CloudSyncProtocol.s3 ? 'S3' : 'WebDAV'}) · 同步画廊与角色资产库 · 支持局域网直连'
                    : '跨手机/电脑同步画廊、角色资产库与配置（支持 S3/WebDAV 与局域网 Wi-Fi 直连）',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12),
              ),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const CloudSyncScreen()),
              ),
            ),
          ),
          const SizedBox(height: 12),

          // 4. 绘图与外观偏好
          _SectionCard(
            title: str.preferencesSection,
            icon: Icons.palette_outlined,
            children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(str.interfaceLanguage),
                trailing: DropdownButton<String>(
                  value: _language,
                  underline: const SizedBox.shrink(),
                  items: const [
                    DropdownMenuItem(value: 'auto', child: Text('跟随系统 / Auto')),
                    DropdownMenuItem(value: 'zh', child: Text('简体中文')),
                    DropdownMenuItem(value: 'en', child: Text('English')),
                  ],
                  onChanged: (v) {
                    if (v != null) setState(() => _language = v);
                  },
                ),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(str.interfaceTheme),
                trailing: DropdownButton<ThemeMode>(
                  value: _themeMode,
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
                    if (v != null) setState(() => _themeMode = v);
                  },
                ),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(str.refImageEditAction),
                trailing: DropdownButton<ReferenceImageEditAction>(
                  value: _referenceImageEditAction,
                  underline: const SizedBox.shrink(),
                  items: [
                    DropdownMenuItem(
                      value: ReferenceImageEditAction.ask,
                      child: Text(str.isEnglish ? 'Ask each time' : '每次询问'),
                    ),
                    DropdownMenuItem(
                      value: ReferenceImageEditAction.sketch,
                      child: Text(str.isEnglish ? 'Sketch Board' : '直接进画板'),
                    ),
                    DropdownMenuItem(
                      value: ReferenceImageEditAction.mask,
                      child: Text(str.isEnglish ? 'Mask Editor' : '直接进遮罩'),
                    ),
                  ],
                  onChanged: (v) {
                    if (v != null) setState(() => _referenceImageEditAction = v);
                  },
                ),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(str.retryStrategy),
                trailing: DropdownButton<RetryMode>(
                  value: _retryMode,
                  underline: const SizedBox.shrink(),
                  items: [
                    DropdownMenuItem(
                      value: RetryMode.newTask,
                      child: Text(str.isEnglish ? 'New task' : '新建任务'),
                    ),
                    DropdownMenuItem(
                      value: RetryMode.overwriteFailed,
                      child: Text(str.isEnglish ? 'Overwrite failed' : '覆盖失败'),
                    ),
                    DropdownMenuItem(
                      value: RetryMode.overwriteAll,
                      child: Text(str.isEnglish ? 'Overwrite any' : '覆盖原任务'),
                    ),
                  ],
                  onChanged: (v) {
                    if (v != null) setState(() => _retryMode = v);
                  },
                ),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(str.clearAfterSubmit),
                value: _clearInputAfterSubmit,
                onChanged: (v) => setState(() => _clearInputAfterSubmit = v),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(str.persistDraft),
                value: _persistInputOnRestart,
                onChanged: (v) => setState(() => _persistInputOnRestart = v),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(str.tempReuseProfile),
                subtitle: Text(
                  str.isEnglish
                      ? 'Reusing a task only overrides the next submission without changing global default'
                      : '复用历史任务时仅临时生效，提交后自动还原默认配置',
                ),
                value: _reuseTaskApiProfileTemporarily,
                onChanged: (v) =>
                    setState(() => _reuseTaskApiProfileTemporarily = v),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(str.alwaysShowRetry),
                value: _alwaysShowRetryButton,
                onChanged: (v) => setState(() => _alwaysShowRetryButton = v),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(str.allowPromptRewrite),
                subtitle: Text(
                  str.isEnglish
                      ? 'When off, prepends anti-rewrite instructions'
                      : '关闭时自动附加防改写约束指令',
                ),
                value: _allowPromptRewrite,
                onChanged: (v) => setState(() => _allowPromptRewrite = v),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(str.geminiPromptHints),
                subtitle: Text(
                  str.isEnglish
                      ? 'Prepends image generation hint for native Gemini requests'
                      : '原生 Gemini 图像请求自动附带生图指令前缀，提升出图稳定性',
                ),
                value: _imagePromptHints,
                onChanged: (v) => setState(() => _imagePromptHints = v),
              ),
              const Divider(height: 18),
              Text(
                str.isEnglish
                    ? 'Prompt Tag Autocomplete (TagComplete)'
                    : '提示词自动补全（TagComplete / Danbooru 词库）',
                style: Theme.of(context)
                    .textTheme
                    .labelLarge
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(str.isEnglish ? 'Enable tag autocomplete' : '开启提示词自动补全'),
                subtitle: Text(
                  str.isEnglish
                      ? 'Built-in 140k+ Danbooru tags, aliases, quality tags, chants (<c:) & zh translations'
                      : '内置 14 万+ Danbooru 标签、别名、质量词、咒语 (<c:) 与中文翻译检索，支持 * 模糊匹配',
                ),
                value: _tagAutocomplete.enabled,
                onChanged: (v) => setState(
                  () => _tagAutocomplete = _tagAutocomplete.copyWith(enabled: v),
                ),
              ),
              if (_tagAutocomplete.enabled) ...[
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(str.isEnglish
                      ? 'Replace underscores with spaces'
                      : '插入时下划线转为空格'),
                  value: _tagAutocomplete.replaceUnderscores,
                  onChanged: (v) => setState(
                    () => _tagAutocomplete =
                        _tagAutocomplete.copyWith(replaceUnderscores: v),
                  ),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(str.isEnglish
                      ? 'Append comma automatically'
                      : '插入后自动追加逗号与空格'),
                  value: _tagAutocomplete.appendComma,
                  onChanged: (v) => setState(
                    () => _tagAutocomplete =
                        _tagAutocomplete.copyWith(appendComma: v),
                  ),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(str.isEnglish
                      ? 'Escape parentheses'
                      : '自动转义圆括号 ( )'),
                  value: _tagAutocomplete.escapeParentheses,
                  onChanged: (v) => setState(
                    () => _tagAutocomplete =
                        _tagAutocomplete.copyWith(escapeParentheses: v),
                  ),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(str.isEnglish
                      ? 'Search aliases & translations'
                      : '检索标签别名与中文翻译'),
                  value: _tagAutocomplete.searchByAlias &&
                      _tagAutocomplete.searchByTranslation,
                  onChanged: (v) => setState(
                    () => _tagAutocomplete = _tagAutocomplete.copyWith(
                      searchByAlias: v,
                      searchByTranslation: v,
                    ),
                  ),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(str.isEnglish
                      ? 'Prioritize frequent tags'
                      : '常用词优先排序 (✨)'),
                  value: _tagAutocomplete.frequencySort,
                  onChanged: (v) => setState(
                    () => _tagAutocomplete =
                        _tagAutocomplete.copyWith(frequencySort: v),
                  ),
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: () async {
                        final picked = await FilePicker.pickFile(
                          type: FileType.custom,
                          allowedExtensions: const ['csv', 'txt'],
                        );
                        final path = picked?.path;
                        if (path == null || !context.mounted) return;
                        try {
                          final content = await File(path).readAsString();
                          final count = await ref
                              .read(tagAutocompleteServiceProvider)
                              .importCustomTagsCsv(content);
                          if (context.mounted) {
                            AppToast.success(context, '已导入 $count 条自定义扩展标签');
                          }
                        } catch (e) {
                          if (context.mounted) AppToast.error(context, '导入失败：$e');
                        }
                      },
                      icon: const Icon(Icons.upload_file_outlined, size: 16),
                      label: const Text('导入自定义标签 CSV',
                          maxLines: 1, softWrap: false),
                    ),
                    OutlinedButton.icon(
                      onPressed: () async {
                        final picked = await FilePicker.pickFile(
                          type: FileType.custom,
                          allowedExtensions: const ['csv', 'txt'],
                        );
                        final path = picked?.path;
                        if (path == null || !context.mounted) return;
                        try {
                          final content = await File(path).readAsString();
                          final count = await ref
                              .read(tagAutocompleteServiceProvider)
                              .importCustomTranslationsCsv(content);
                          if (context.mounted) {
                            AppToast.success(context, '已导入 $count 条翻译映射');
                          }
                        } catch (e) {
                          if (context.mounted) AppToast.error(context, '导入失败：$e');
                        }
                      },
                      icon: const Icon(Icons.translate_rounded, size: 16),
                      label: const Text('导入翻译 CSV',
                          maxLines: 1, softWrap: false),
                    ),
                    OutlinedButton.icon(
                      onPressed: () async {
                        final ok = await ConfirmDialog.show(
                          context,
                          title: '重置常用词统计',
                          content: '确定清空已记录的常用标签频率排序数据吗？',
                          confirmLabel: '重置',
                          destructive: true,
                        );
                        if (ok && context.mounted) {
                          await ref
                              .read(tagAutocompleteServiceProvider)
                              .resetUsageCounts();
                          if (context.mounted) AppToast.success(context, '已重置常用词排序');
                        }
                      },
                      icon: const Icon(Icons.restart_alt_rounded, size: 16),
                      label: const Text('重置常用词',
                          maxLines: 1, softWrap: false),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
              ],
              const Divider(height: 18),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(str.autoAddToCollection),
                value: _saveTasksToActiveFavoriteCollection,
                onChanged: (v) =>
                    setState(() => _saveTasksToActiveFavoriteCollection = v),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(str.batchPromptMode),
                subtitle: Text(
                  str.isEnglish
                      ? 'Separate multiple prompts with two blank lines'
                      : '提示词之间空两行即可批量并发或排队生图',
                ),
                value: _batchPromptEnabled,
                onChanged: (v) => setState(() => _batchPromptEnabled = v),
              ),
              if (_batchPromptEnabled) ...[
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(str.batchConcurrent),
                  subtitle: Text(
                    _batchConcurrent
                        ? (str.isEnglish ? 'Run multiple prompts in parallel' : '当前：按并发数同时执行')
                        : (str.isEnglish ? 'Run one prompt at a time in queue' : '当前：排队逐条顺序执行'),
                  ),
                  value: _batchConcurrent,
                  onChanged: (v) => setState(() => _batchConcurrent = v),
                ),
                if (_batchConcurrent) ...[
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(str.batchLimitConcurrency),
                    value: _batchConcurrencyLimited,
                    onChanged: (v) =>
                        setState(() => _batchConcurrencyLimited = v),
                  ),
                  if (_batchConcurrencyLimited)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(str.isEnglish ? 'Max Concurrency' : '批量最大并发数'),
                      trailing: DropdownButton<int>(
                        value: _batchConcurrency,
                        underline: const SizedBox.shrink(),
                        items: [
                          for (final n in [1, 2, 3, 4, 6])
                            DropdownMenuItem(value: n, child: Text('$n')),
                        ],
                        onChanged: (v) {
                          if (v != null) setState(() => _batchConcurrency = v);
                        },
                      ),
                    ),
                ],
              ],
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Agent 协作模式'),
                trailing: DropdownButton<AgentApiConfigMode>(
                  value: _agentApiConfigMode,
                  underline: const SizedBox.shrink(),
                  items: const [
                    DropdownMenuItem(value: AgentApiConfigMode.off, child: Text('沿用当前')),
                    DropdownMenuItem(value: AgentApiConfigMode.native, child: Text('原生模式')),
                    DropdownMenuItem(value: AgentApiConfigMode.hybrid, child: Text('混合拆分')),
                  ],
                  onChanged: (v) {
                    if (v != null) setState(() => _agentApiConfigMode = v);
                  },
                ),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Agent 文本对话配置'),
                subtitle: const Text('留空则直接用当前图像配置多轮创作'),
                trailing: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 148),
                  child: DropdownButton<String?>(
                    value: resolvedAgentTextProfileId,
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
                    onChanged: (v) => setState(() => _agentTextProfileId = v),
                  ),
                ),
              ),
              if (_agentApiConfigMode == AgentApiConfigMode.hybrid)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Agent 独立图像配置'),
                  trailing: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 148),
                    child: DropdownButton<String?>(
                      value: resolvedAgentImageProfileId,
                      isExpanded: true,
                      underline: const SizedBox.shrink(),
                      items: [
                        const DropdownMenuItem<String?>(
                          value: null,
                          child: Text('沿用当前', maxLines: 1, overflow: TextOverflow.ellipsis),
                        ),
                        for (final p in settings.profiles)
                          DropdownMenuItem<String?>(
                            value: p.id,
                            child: Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                          ),
                      ],
                      onChanged: (v) => setState(() => _agentImageProfileId = v),
                    ),
                  ),
                ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Agent 最大工具轮数'),
                trailing: DropdownButton<int>(
                  value: _agentMaxToolRounds,
                  underline: const SizedBox.shrink(),
                  items: [
                    for (final n in [4, 8, 12, 15, 20])
                      DropdownMenuItem(value: n, child: Text('$n 轮')),
                  ],
                  onChanged: (v) {
                    if (v != null) setState(() => _agentMaxToolRounds = v);
                  },
                ),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('启动时自动检查新版本'),
                value: _autoCheckUpdate,
                onChanged: (v) => setState(() => _autoCheckUpdate = v),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // 5. 本地存储统计与选择性数据管理
          _SectionCard(
            title: str.localDataSection,
            icon: Icons.storage_outlined,
            trailing: IconButton(
              tooltip: str.isEnglish ? 'Refresh usage' : '刷新统计',
              visualDensity: VisualDensity.compact,
              icon: _loadingStorage
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh_rounded, size: 18),
              onPressed: _loadingStorage ? null : _refreshStorageStats,
            ),
            children: [
              // 存储占用统计条
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: theme.dividerColor),
                ),
                child: _storageStats == null
                    ? Text(
                        str.isEnglish ? 'Calculating storage...' : '正在统计本地空间占用…',
                        style: theme.textTheme.bodySmall,
                      )
                    : Wrap(
                        spacing: 14,
                        runSpacing: 4,
                        children: [
                          Text(
                            '${str.isEnglish ? 'Images' : '本地图片'}: ${_storageStats!.imageCount} (${_formatBytes(_storageStats!.imageBytes)})',
                            style: theme.textTheme.bodySmall,
                          ),
                          Text(
                            '${str.isEnglish ? 'Database' : '数据库'}: ${_formatBytes(_storageStats!.dbBytes)}',
                            style: theme.textTheme.bodySmall,
                          ),
                          Text(
                            '${str.isEnglish ? 'Total' : '总计'}: ${_formatBytes(_storageStats!.imageBytes + _storageStats!.dbBytes)}',
                            style: theme.textTheme.bodySmall
                                ?.copyWith(fontWeight: FontWeight.w700),
                          ),
                        ],
                      ),
              ),
              const SizedBox(height: 10),

              // 选择性导出备份
              Wrap(
                spacing: 8,
                children: [
                  FilterChip(
                    label: Text(str.includeConfig, style: const TextStyle(fontSize: 12)),
                    selected: _exportConfig,
                    onSelected: (v) => setState(() => _exportConfig = v),
                  ),
                  FilterChip(
                    label: Text(str.includeTasks, style: const TextStyle(fontSize: 12)),
                    selected: _exportTasks,
                    onSelected: (v) => setState(() => _exportTasks = v),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: (_exportConfig || _exportTasks) ? _exportBackup : null,
                  icon: const Icon(Icons.upload_file_rounded, size: 17),
                  label: Text(str.exportBackup, maxLines: 1, softWrap: false),
                ),
              ),
              const Divider(height: 20),

              // 选择性导入备份
              Wrap(
                spacing: 8,
                children: [
                  FilterChip(
                    label: Text(str.includeConfig, style: const TextStyle(fontSize: 12)),
                    selected: _importConfig,
                    onSelected: (v) => setState(() => _importConfig = v),
                  ),
                  FilterChip(
                    label: Text(str.includeTasks, style: const TextStyle(fontSize: 12)),
                    selected: _importTasks,
                    onSelected: (v) => setState(() => _importTasks = v),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: (_importConfig || _importTasks) ? _importBackup : null,
                  icon: const Icon(Icons.download_for_offline_outlined, size: 17),
                  label: Text(str.importBackup, maxLines: 1, softWrap: false),
                ),
              ),
              const Divider(height: 20),

              // 选择性清空本机数据
              Wrap(
                spacing: 8,
                children: [
                  FilterChip(
                    label: Text(str.includeConfig, style: const TextStyle(fontSize: 12)),
                    selected: _clearConfig,
                    onSelected: (v) => setState(() => _clearConfig = v),
                  ),
                  FilterChip(
                    label: Text(str.includeTasks, style: const TextStyle(fontSize: 12)),
                    selected: _clearTasks,
                    onSelected: (v) => setState(() => _clearTasks = v),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: theme.colorScheme.error,
                    side: BorderSide(color: theme.colorScheme.error.withValues(alpha: 0.5)),
                  ),
                  onPressed: (_clearConfig || _clearTasks) ? _clearLocalData : null,
                  icon: const Icon(Icons.delete_forever_outlined, size: 17),
                  label: Text(str.clearLocalData, maxLines: 1, softWrap: false),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // 6. 致谢与关于
          _SectionCard(
            title: str.aboutSection,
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
                          'v1.7.1 · Flutter Android & Windows AI 绘画客户端',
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
                leading: const Icon(Icons.system_update_outlined),
                title: Text(str.checkUpdate),
                subtitle: const Text('检查 GitHub Releases 最新版（Android / Windows）'),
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
                  applicationVersion: '1.7.1',
                ),
              ),
            ],
          ),
        ],
            ),
          ),
        ),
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
      body: ListView(
        padding: const EdgeInsets.all(16),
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
