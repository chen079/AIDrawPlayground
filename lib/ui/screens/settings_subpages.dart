import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/app_strings.dart';
import '../../domain/config_link_parser.dart';
import '../../domain/reference_presets.dart';
import '../../models/api_profile.dart';
import '../../models/app_settings.dart';
import '../../services/gallery_saver_service.dart';
import '../../services/image_transcode_service.dart';
import '../../state/agent_controller.dart';
import '../../state/reference_assets_controller.dart';
import '../../state/services_provider.dart';
import '../../state/tasks_controller.dart';
import '../widgets/app_toast.dart';
import '../widgets/confirm_dialog.dart';

/// 设置页通用分组卡片
class SettingsSectionCard extends StatelessWidget {
  final String title;
  final IconData icon;
  final Widget? trailing;
  final List<Widget> children;

  const SettingsSectionCard({
    super.key,
    required this.title,
    required this.icon,
    this.trailing,
    required this.children,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    return Container(
      decoration: BoxDecoration(
        color: theme.cardColor,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(
          color: theme.dividerColor.withValues(alpha: 0.9),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.22 : 0.04),
            blurRadius: 16,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Material(
        color: Colors.transparent,
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 15, 14, 14),
          child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: theme.colorScheme.primary,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    icon,
                    size: 18,
                    color: theme.colorScheme.onPrimary,
                  ),
                ),
                const SizedBox(width: 10),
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
            const SizedBox(height: 10),
            ...children,
          ],
        ),
      ),
      ),
    );
  }
}

/// 统一居中限宽容器，适配手机与桌面宽屏
class SettingsPageBody extends StatelessWidget {
  final List<Widget> children;

  const SettingsPageBody({super.key, required this.children});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 780),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 36),
          children: children,
        ),
      ),
    );
  }
}

/// 子页 1：绘图、输入与网络重试设置（所有修改即时生效保存）
class CreationSettingsScreen extends ConsumerWidget {
  const CreationSettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final notifier = ref.read(settingsProvider.notifier);
    final str = AppStrings.of(context, settings.language);

    return Scaffold(
      appBar: AppBar(title: Text(str.creationSettingsTitle)),
      body: SettingsPageBody(
        children: [
          SettingsSectionCard(
            title: str.isEnglish ? 'Network & Retry' : '网络与重试',
            icon: Icons.autorenew_rounded,
            children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(str.networkAutoRetry),
                subtitle: Text(
                  str.isEnglish
                      ? 'Automatically retry transient network/timeout/5xx errors without manual restart'
                      : '遇到断网、超时或网关波动时自动重试，无需手动点击重绘',
                ),
                trailing: DropdownButton<int>(
                  value: settings.networkAutoRetryCount,
                  underline: const SizedBox.shrink(),
                  items: [
                    DropdownMenuItem(
                      value: 0,
                      child: Text(str.isEnglish ? 'Off' : '关闭'),
                    ),
                    for (final n in [1, 2, 3, 5])
                      DropdownMenuItem(
                        value: n,
                        child: Text(str.isEnglish ? '$n times' : '$n 次'),
                      ),
                  ],
                  onChanged: (v) {
                    if (v != null) {
                      notifier.update((s) => s.copyWith(networkAutoRetryCount: v));
                    }
                  },
                ),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(str.retryStrategy),
                trailing: DropdownButton<RetryMode>(
                  value: settings.retryMode,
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
                    if (v != null) {
                      notifier.update((s) => s.copyWith(retryMode: v));
                    }
                  },
                ),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(str.alwaysShowRetry),
                value: settings.alwaysShowRetryButton,
                onChanged: (v) =>
                    notifier.update((s) => s.copyWith(alwaysShowRetryButton: v)),
              ),
            ],
          ),
          const SizedBox(height: 12),

          SettingsSectionCard(
            title: str.isEnglish ? 'Input & References' : '输入与参考图行为',
            icon: Icons.edit_note_rounded,
            children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(str.refImageEditAction),
                trailing: DropdownButton<ReferenceImageEditAction>(
                  value: settings.referenceImageEditAction,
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
                    if (v != null) {
                      notifier.update((s) => s.copyWith(referenceImageEditAction: v));
                    }
                  },
                ),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(str.clearAfterSubmit),
                value: settings.clearInputAfterSubmit,
                onChanged: (v) =>
                    notifier.update((s) => s.copyWith(clearInputAfterSubmit: v)),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(str.persistDraft),
                value: settings.persistInputOnRestart,
                onChanged: (v) =>
                    notifier.update((s) => s.copyWith(persistInputOnRestart: v)),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(str.tempReuseProfile),
                subtitle: Text(
                  str.isEnglish
                      ? 'Reusing a task only overrides the next submission without changing global default'
                      : '复用历史任务时仅临时生效，提交后自动还原默认配置',
                ),
                value: settings.reuseTaskApiProfileTemporarily,
                onChanged: (v) => notifier.update(
                  (s) => s.copyWith(reuseTaskApiProfileTemporarily: v),
                ),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(str.autoAddToCollection),
                value: settings.saveTasksToActiveFavoriteCollection,
                onChanged: (v) => notifier.update(
                  (s) => s.copyWith(saveTasksToActiveFavoriteCollection: v),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          SettingsSectionCard(
            title: str.isEnglish ? 'Prompt Directives' : '提示词与模型指令',
            icon: Icons.auto_fix_high_outlined,
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(str.allowPromptRewrite),
                subtitle: Text(
                  str.isEnglish
                      ? 'When off, prepends anti-rewrite instructions'
                      : '关闭时自动附加防改写约束指令',
                ),
                value: settings.allowPromptRewrite,
                onChanged: (v) =>
                    notifier.update((s) => s.copyWith(allowPromptRewrite: v)),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(str.geminiPromptHints),
                subtitle: Text(
                  str.isEnglish
                      ? 'Prepends image generation hint for native Gemini requests'
                      : '原生 Gemini 图像请求自动附带生图指令前缀，提升出图稳定性',
                ),
                value: settings.imagePromptHints,
                onChanged: (v) =>
                    notifier.update((s) => s.copyWith(imagePromptHints: v)),
              ),
            ],
          ),
          const SizedBox(height: 12),

          SettingsSectionCard(
            title: str.isEnglish ? 'Batch Prompt Mode' : '多提示词批量提交',
            icon: Icons.dynamic_feed_outlined,
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(str.batchPromptMode),
                subtitle: Text(
                  str.isEnglish
                      ? 'Separate multiple prompts with two blank lines'
                      : '提示词之间空两行即可批量并发或排队生图',
                ),
                value: settings.batchPromptEnabled,
                onChanged: (v) =>
                    notifier.update((s) => s.copyWith(batchPromptEnabled: v)),
              ),
              if (settings.batchPromptEnabled) ...[
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(str.batchConcurrent),
                  subtitle: Text(
                    settings.batchConcurrent
                        ? (str.isEnglish ? 'Run multiple prompts in parallel' : '当前：按并发数同时执行')
                        : (str.isEnglish ? 'Run one prompt at a time in queue' : '当前：排队逐条顺序执行'),
                  ),
                  value: settings.batchConcurrent,
                  onChanged: (v) =>
                      notifier.update((s) => s.copyWith(batchConcurrent: v)),
                ),
                if (settings.batchConcurrent) ...[
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(str.batchLimitConcurrency),
                    value: settings.batchConcurrencyLimited,
                    onChanged: (v) => notifier.update(
                      (s) => s.copyWith(batchConcurrencyLimited: v),
                    ),
                  ),
                  if (settings.batchConcurrencyLimited)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(str.isEnglish ? 'Max Concurrency' : '批量最大并发数'),
                      trailing: DropdownButton<int>(
                        value: settings.batchConcurrency,
                        underline: const SizedBox.shrink(),
                        items: [
                          for (final n in [1, 2, 3, 4, 6])
                            DropdownMenuItem(value: n, child: Text('$n')),
                        ],
                        onChanged: (v) {
                          if (v != null) {
                            notifier.update((s) => s.copyWith(batchConcurrency: v));
                          }
                        },
                      ),
                    ),
                ],
              ],
            ],
          ),
        ],
      ),
    );
  }
}

/// 子页 2：提示词自动补全（TagComplete / Danbooru 词库）
class TagAutocompleteSettingsScreen extends ConsumerWidget {
  const TagAutocompleteSettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final notifier = ref.read(settingsProvider.notifier);
    final opts = settings.tagAutocomplete;
    final str = AppStrings.of(context, settings.language);

    return Scaffold(
      appBar: AppBar(title: Text(str.tagAutocompleteTitle)),
      body: SettingsPageBody(
        children: [
          SettingsSectionCard(
            title: str.isEnglish ? 'Autocomplete Behavior' : '补全开关与格式',
            icon: Icons.tag_rounded,
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(str.isEnglish ? 'Enable tag autocomplete' : '开启提示词自动补全'),
                subtitle: Text(
                  str.isEnglish
                      ? 'Built-in 140k+ Danbooru tags, aliases, quality tags, chants (<c:) & zh translations'
                      : '内置 14 万+ Danbooru 标签、别名、质量词、咒语 (<c:) 与中文翻译检索，支持 * 模糊匹配',
                ),
                value: opts.enabled,
                onChanged: (v) => notifier.update(
                  (s) => s.copyWith(tagAutocomplete: opts.copyWith(enabled: v)),
                ),
              ),
              if (opts.enabled) ...[
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    str.isEnglish ? 'Replace underscores with spaces' : '插入时下划线转为空格',
                  ),
                  value: opts.replaceUnderscores,
                  onChanged: (v) => notifier.update(
                    (s) => s.copyWith(
                      tagAutocomplete: opts.copyWith(replaceUnderscores: v),
                    ),
                  ),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    str.isEnglish ? 'Append comma automatically' : '插入后自动追加逗号与空格',
                  ),
                  value: opts.appendComma,
                  onChanged: (v) => notifier.update(
                    (s) => s.copyWith(
                      tagAutocomplete: opts.copyWith(appendComma: v),
                    ),
                  ),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    str.isEnglish ? 'Escape parentheses' : '自动转义圆括号 ( )',
                  ),
                  value: opts.escapeParentheses,
                  onChanged: (v) => notifier.update(
                    (s) => s.copyWith(
                      tagAutocomplete: opts.copyWith(escapeParentheses: v),
                    ),
                  ),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    str.isEnglish ? 'Search aliases & translations' : '检索标签别名与中文翻译',
                  ),
                  value: opts.searchByAlias && opts.searchByTranslation,
                  onChanged: (v) => notifier.update(
                    (s) => s.copyWith(
                      tagAutocomplete: opts.copyWith(
                        searchByAlias: v,
                        searchByTranslation: v,
                      ),
                    ),
                  ),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    str.isEnglish ? 'Prioritize frequent tags' : '常用词优先排序 (✨)',
                  ),
                  value: opts.frequencySort,
                  onChanged: (v) => notifier.update(
                    (s) => s.copyWith(
                      tagAutocomplete: opts.copyWith(frequencySort: v),
                    ),
                  ),
                ),
              ],
            ],
          ),
          if (opts.enabled) ...[
            const SizedBox(height: 12),
            SettingsSectionCard(
              title: str.isEnglish ? 'Custom Dictionaries' : '扩展词库与常用词',
              icon: Icons.library_books_outlined,
              children: [
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.upload_file_outlined),
                  title: const Text('导入自定义标签 CSV'),
                  subtitle: const Text('支持标准 Danbooru / TagComplete CSV 格式'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () async {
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
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.translate_rounded),
                  title: const Text('导入中文翻译 CSV'),
                  subtitle: const Text('每行格式：tag_name,中文翻译'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () async {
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
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    Icons.restart_alt_rounded,
                    color: Theme.of(context).colorScheme.error,
                  ),
                  title: const Text('重置常用词频率统计'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () async {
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
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// 子页 3：Agent 对话创作配置
class AgentSettingsScreen extends ConsumerWidget {
  const AgentSettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final notifier = ref.read(settingsProvider.notifier);
    final str = AppStrings.of(context, settings.language);

    final resolvedTextId = (settings.agentTextProfileId != null &&
            settings.profiles.any((p) => p.id == settings.agentTextProfileId))
        ? settings.agentTextProfileId
        : null;
    final resolvedImageId = (settings.agentImageProfileId != null &&
            settings.profiles.any((p) => p.id == settings.agentImageProfileId))
        ? settings.agentImageProfileId
        : null;

    return Scaffold(
      appBar: AppBar(title: Text(str.agentSettingsTitle)),
      body: SettingsPageBody(
        children: [
          SettingsSectionCard(
            title: str.isEnglish ? 'Agent Pipeline' : 'Agent 模型与轮次',
            icon: Icons.smart_toy_outlined,
            children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Agent 协作模式'),
                subtitle: const Text('选择沿用当前配置、原生 Responses 模式或文本/生图分离'),
                trailing: DropdownButton<AgentApiConfigMode>(
                  value: settings.agentApiConfigMode,
                  underline: const SizedBox.shrink(),
                  items: const [
                    DropdownMenuItem(value: AgentApiConfigMode.off, child: Text('沿用当前')),
                    DropdownMenuItem(value: AgentApiConfigMode.native, child: Text('原生模式')),
                    DropdownMenuItem(value: AgentApiConfigMode.hybrid, child: Text('混合拆分')),
                  ],
                  onChanged: (v) {
                    if (v != null) {
                      notifier.update((s) => s.copyWith(agentApiConfigMode: v));
                    }
                  },
                ),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Agent 文本对话配置'),
                subtitle: const Text('留空则直接用当前图像配置多轮创作'),
                trailing: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 160),
                  child: DropdownButton<String?>(
                    value: resolvedTextId,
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
                    onChanged: (v) => notifier.update(
                      (s) => s.copyWith(
                        agentTextProfileId: v,
                        clearAgentTextProfile: v == null,
                      ),
                    ),
                  ),
                ),
              ),
              if (settings.agentApiConfigMode == AgentApiConfigMode.hybrid)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Agent 独立图像配置'),
                  trailing: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 160),
                    child: DropdownButton<String?>(
                      value: resolvedImageId,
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
                      onChanged: (v) => notifier.update(
                        (s) => s.copyWith(
                          agentImageProfileId: v,
                          clearAgentImageProfile: v == null,
                        ),
                      ),
                    ),
                  ),
                ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Agent 最大工具轮数'),
                trailing: DropdownButton<int>(
                  value: settings.agentMaxToolRounds,
                  underline: const SizedBox.shrink(),
                  items: [
                    for (final n in [4, 8, 12, 15, 20])
                      DropdownMenuItem(value: n, child: Text('$n 轮')),
                  ],
                  onChanged: (v) {
                    if (v != null) {
                      notifier.update((s) => s.copyWith(agentMaxToolRounds: v));
                    }
                  },
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 子页 4：自定义 HTTP 服务商（JSON 协议模板管理）
class CustomProvidersSettingsScreen extends ConsumerWidget {
  const CustomProvidersSettingsScreen({super.key});

  Future<void> _openEditor(
    BuildContext context,
    WidgetRef ref, [
    CustomProviderDefinition? existing,
  ]) async {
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
    ctrl.dispose();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final str = AppStrings.of(context, settings.language);
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: Text(str.isEnglish ? 'Custom HTTP Providers' : '自定义 HTTP 服务商'),
        actions: [
          FilledButton.tonalIcon(
            onPressed: () => _openEditor(context, ref),
            icon: const Icon(Icons.add_rounded, size: 17),
            label: const Text('导入 JSON', maxLines: 1, softWrap: false),
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: SettingsPageBody(
        children: [
          SettingsSectionCard(
            title: str.customProvidersSection,
            icon: Icons.extension_outlined,
            children: [
              if (settings.customProviders.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    '已内置 APIMart 与 sub2api（异步）模板；点击右上角「导入 JSON」可接入任意与 gpt_image_playground 兼容的自定义服务商。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                      height: 1.5,
                    ),
                  ),
                )
              else
                for (final cp in settings.customProviders)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(cp.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: Text(
                      'ID: ${cp.id} · ${cp.modelOverrides.length} 条模型覆写规则',
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: '编辑',
                          icon: const Icon(Icons.edit_outlined, size: 18),
                          onPressed: () => _openEditor(context, ref, cp),
                        ),
                        IconButton(
                          tooltip: '删除',
                          icon: Icon(
                            Icons.delete_outline_rounded,
                            size: 18,
                            color: theme.colorScheme.error,
                          ),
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
        ],
      ),
    );
  }
}

/// 子页 5：本地存储与备份管理（将重复的 6 个 Chip 折叠进操作弹窗，界面清爽无冗余）
class DataManagementScreen extends ConsumerStatefulWidget {
  const DataManagementScreen({super.key});

  static String formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / 1024 / 1024).toStringAsFixed(2)} MB';
    }
    return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
  }

  @override
  ConsumerState<DataManagementScreen> createState() => _DataManagementScreenState();
}

class _DataManagementScreenState extends ConsumerState<DataManagementScreen> {
  ({int imageCount, int imageBytes, int dbBytes})? _stats;
  bool _loading = false;
  bool _repairing = false;
  String? _repairStatus;

  @override
  void initState() {
    super.initState();
    _refreshStats();
  }

  Future<void> _refreshStats() async {
    setState(() => _loading = true);
    try {
      final imgStats = await ref.read(imageStoreProvider).getStorageStats();
      final dbBytes = await ref.read(localDatabaseProvider).getDatabaseSizeBytes();
      if (mounted) {
        setState(() {
          _stats = (
            imageCount: imgStats.count,
            imageBytes: imgStats.bytes,
            dbBytes: dbBytes,
          );
        });
      }
    } catch (_) {
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<({bool config, bool tasks})?> _pickScopeDialog({
    required String title,
    required String confirmLabel,
    bool initialConfig = true,
    bool initialTasks = true,
    bool destructive = false,
  }) async {
    var config = initialConfig;
    var tasks = initialTasks;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModal) => AlertDialog(
          title: Text(title),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('API 配置与偏好设置'),
                value: config,
                onChanged: (v) => setModal(() => config = v ?? false),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('画廊任务、收藏夹、Agent 对话与图片'),
                value: tasks,
                onChanged: (v) => setModal(() => tasks = v ?? false),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              style: destructive
                  ? FilledButton.styleFrom(
                      backgroundColor: Theme.of(ctx).colorScheme.error,
                      foregroundColor: Theme.of(ctx).colorScheme.onError,
                    )
                  : null,
              onPressed: (!config && !tasks)
                  ? null
                  : () => Navigator.of(ctx).pop(true),
              child: Text(confirmLabel),
            ),
          ],
        ),
      ),
    );
    if (ok != true) return null;
    return (config: config, tasks: tasks);
  }

  Future<void> _exportBackup() async {
    final scope = await _pickScopeDialog(
      title: '导出本地备份',
      confirmLabel: '开始导出',
    );
    if (scope == null || !mounted) return;
    try {
      final zip = await ref.read(backupServiceProvider).exportFullBackupZip(
            includeConfig: scope.config,
            includeTasks: scope.tasks,
          );
      try {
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
      } finally {
        // 桌面端已通过另存为复制字节，立即清理临时 ZIP 防止占空间与残留
        if (GallerySaverService.isDesktop) {
          try {
            if (await zip.exists()) await zip.delete();
          } catch (_) {}
        }
      }
    } catch (e) {
      if (mounted) AppToast.error(context, '导出失败：$e');
    }
  }

  Future<void> _importBackup() async {
    final scope = await _pickScopeDialog(
      title: '导入本地备份',
      confirmLabel: '选择备份文件',
    );
    if (scope == null || !mounted) return;
    try {
      final picked = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: const ['zip', 'json'],
      );
      if (picked?.path == null || !mounted) return;
      final summary = await ref.read(backupServiceProvider).importBackupFile(
            File(picked!.path!),
            importConfig: scope.config,
            importTasks: scope.tasks,
          );
      await ref.read(imageStoreProvider).warmup();
      await ref.read(settingsProvider.notifier).load();
      await ref.read(tasksProvider.notifier).loadAndRecover();
      await ref.read(referenceAssetsProvider.notifier).load();
      await ref.read(agentProvider.notifier).load();
      await _refreshStats();
      if (mounted) {
        AppToast.success(
          context,
          '导入完成：${summary.importedTasks} 个任务、${summary.importedProfiles} 个配置、${summary.importedImages} 张图片',
        );
      }
    } catch (e) {
      if (mounted) AppToast.error(context, '导入失败：$e');
    }
  }

  Future<void> _clearLocalData() async {
    final scope = await _pickScopeDialog(
      title: '清空本机数据',
      confirmLabel: '永久清空',
      initialConfig: false,
      initialTasks: true,
      destructive: true,
    );
    if (scope == null || !mounted) return;
    await ref.read(tasksProvider.notifier).clearLocalData(
          clearConfig: scope.config,
          clearTasks: scope.tasks,
        );
    if (scope.tasks) {
      await ref.read(agentProvider.notifier).load();
    }
    await _refreshStats();
    if (mounted) {
      AppToast.success(context, '已清空所选本机数据');
    }
  }

  Future<void> _repairIncompatibleImages() async {
    if (_repairing) return;
    setState(() {
      _repairing = true;
      _repairStatus = '正在扫描本机图片格式…';
    });
    try {
      final summary = await ImageTranscodeService.repairIncompatibleStoredImages(
        db: ref.read(localDatabaseProvider),
        imageStore: ref.read(imageStoreProvider),
        cloudSyncService: ref.read(cloudSyncServiceProvider),
        onProgress: (_, _, stage) {
          if (mounted) setState(() => _repairStatus = stage);
        },
      );
      if (summary.repairedCount > 0) {
        ref.read(imageHostServiceProvider).invalidateMemoryCache();
        await ref.read(imageStoreProvider).warmup();
        await ref.read(tasksProvider.notifier).loadAndRecover();
        await ref.read(referenceAssetsProvider.notifier).load();
        await ref.read(agentProvider.notifier).load();
        await _refreshStats();
      }
      if (!mounted) return;
      if (summary.incompatibleFound == 0) {
        AppToast.success(
          context,
          '已扫描 ${summary.scannedFiles} 张图片，全部为标准兼容格式，无需修复',
        );
      } else if (summary.repairedCount > 0 && summary.failedCount == 0) {
        AppToast.success(
          context,
          '已修复 ${summary.repairedCount} 张不兼容图片（转码为标准 JPEG），执行一次云同步即可更新到其他设备',
        );
      } else if (summary.repairedCount > 0) {
        AppToast.info(
          context,
          '已修复 ${summary.repairedCount} 张，另有 ${summary.failedCount} 张当前系统缺少解码器（可在手机端执行一次修复后同步）',
        );
      } else {
        AppToast.info(
          context,
          '发现 ${summary.incompatibleFound} 张 HEIC/AVIF 图片，但当前系统未安装 HEIF/HEVC 扩展；请在手机端点击此项修复后再同步，或在微软商店安装 HEIF 扩展后重试',
        );
      }
    } catch (e) {
      if (mounted) AppToast.error(context, '修复失败：$e');
    } finally {
      if (mounted) {
        setState(() {
          _repairing = false;
          _repairStatus = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final str = AppStrings.of(context, settings.language);
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: Text(str.localDataSection)),
      body: SettingsPageBody(
        children: [
          SettingsSectionCard(
            title: str.localStorageUsage,
            icon: Icons.pie_chart_outline_rounded,
            trailing: IconButton(
              tooltip: str.isEnglish ? 'Refresh usage' : '刷新统计',
              visualDensity: VisualDensity.compact,
              icon: _loading
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh_rounded, size: 18),
              onPressed: _loading ? null : _refreshStats,
            ),
            children: [
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: theme.dividerColor),
                ),
                child: _stats == null
                    ? Text(
                        str.isEnglish ? 'Calculating storage...' : '正在统计本地空间占用…',
                        style: theme.textTheme.bodySmall,
                      )
                    : Wrap(
                        spacing: 16,
                        runSpacing: 6,
                        children: [
                          Text(
                            '${str.isEnglish ? 'Images' : '本地图片'}: ${_stats!.imageCount} 张 (${DataManagementScreen.formatBytes(_stats!.imageBytes)})',
                            style: theme.textTheme.bodySmall,
                          ),
                          Text(
                            '${str.isEnglish ? 'Database' : '数据库'}: ${DataManagementScreen.formatBytes(_stats!.dbBytes)}',
                            style: theme.textTheme.bodySmall,
                          ),
                          Text(
                            '${str.isEnglish ? 'Total' : '总计'}: ${DataManagementScreen.formatBytes(_stats!.imageBytes + _stats!.dbBytes)}',
                            style: theme.textTheme.bodySmall
                                ?.copyWith(fontWeight: FontWeight.w700),
                          ),
                        ],
                      ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          SettingsSectionCard(
            title: str.isEnglish ? 'Backup & Cleanup' : '备份与清理',
            icon: Icons.storage_outlined,
            children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.upload_file_rounded),
                title: Text(str.exportBackup),
                subtitle: const Text('导出 ZIP 压缩备份（可选配置与画廊图片）'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: _exportBackup,
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.download_for_offline_outlined),
                title: Text(str.importBackup),
                subtitle: const Text('从 ZIP / JSON 备份文件增量合并恢复'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: _importBackup,
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: _repairing
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.auto_fix_high_rounded),
                title: const Text('修复不兼容格式图片（HEIC / AVIF 等）'),
                subtitle: Text(
                  _repairStatus ??
                      '扫描并将 HEIC / HEIF / BMP / TIFF 自动转码为标准 JPEG，修复 Windows 灰框与 API 报错',
                ),
                trailing: _repairing
                    ? null
                    : const Icon(Icons.chevron_right_rounded),
                onTap: _repairing ? null : _repairIncompatibleImages,
              ),
              const Divider(height: 12),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  Icons.delete_forever_outlined,
                  color: theme.colorScheme.error,
                ),
                title: Text(
                  str.clearLocalData,
                  style: TextStyle(color: theme.colorScheme.error),
                ),
                subtitle: const Text('按需清空本机任务图片或重置配置（不可撤销）'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: _clearLocalData,
              ),
            ],
          ),
        ],
      ),
    );
  }
}
