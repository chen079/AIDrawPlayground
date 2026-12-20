import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../models/cloud_sync_config.dart';
import '../../services/cloud_sync_service.dart';
import '../../state/agent_controller.dart';
import '../../state/services_provider.dart';
import '../../state/tasks_controller.dart';
import '../widgets/app_toast.dart';
import '../widgets/confirm_dialog.dart';

/// 多设备增量云同步配置页（S3 兼容存储 / WebDAV）
class CloudSyncScreen extends ConsumerStatefulWidget {
  const CloudSyncScreen({super.key});

  @override
  ConsumerState<CloudSyncScreen> createState() => _CloudSyncScreenState();
}

class _CloudSyncScreenState extends ConsumerState<CloudSyncScreen> {
  late bool _enabled;
  late CloudSyncProtocol _protocol;
  late TextEditingController _s3EndpointCtrl;
  late TextEditingController _s3BucketCtrl;
  late TextEditingController _s3RegionCtrl;
  late TextEditingController _s3AkCtrl;
  late TextEditingController _s3SkCtrl;
  late TextEditingController _s3PrefixCtrl;
  late bool _s3PathStyle;

  late TextEditingController _davUrlCtrl;
  late TextEditingController _davUserCtrl;
  late TextEditingController _davPassCtrl;
  late TextEditingController _davPrefixCtrl;

  late bool _syncConfigs;
  late bool _syncTasksAndImages;
  late bool _autoSyncOnStartup;
  late int _concurrency;

  bool _obscureSecret = true;
  bool _testing = false;
  bool _syncing = false;
  CloudSyncProgress? _progress;
  CancelToken? _syncCancel;

  @override
  void initState() {
    super.initState();
    final c = ref.read(settingsProvider).cloudSync;
    _enabled = c.enabled;
    _protocol = c.protocol;
    _s3EndpointCtrl = TextEditingController(text: c.s3Endpoint);
    _s3BucketCtrl = TextEditingController(text: c.s3Bucket);
    _s3RegionCtrl = TextEditingController(text: c.s3Region);
    _s3AkCtrl = TextEditingController(text: c.s3AccessKeyId);
    _s3SkCtrl = TextEditingController(text: c.s3SecretAccessKey);
    _s3PrefixCtrl = TextEditingController(text: c.s3Prefix);
    _s3PathStyle = c.s3PathStyle;

    _davUrlCtrl = TextEditingController(text: c.webdavUrl);
    _davUserCtrl = TextEditingController(text: c.webdavUsername);
    _davPassCtrl = TextEditingController(text: c.webdavPassword);
    _davPrefixCtrl = TextEditingController(text: c.webdavPrefix);

    _syncConfigs = c.syncConfigs;
    _syncTasksAndImages = c.syncTasksAndImages;
    _autoSyncOnStartup = c.autoSyncOnStartup;
    _concurrency = c.concurrency;
  }

  @override
  void dispose() {
    _syncCancel?.cancel();
    _s3EndpointCtrl.dispose();
    _s3BucketCtrl.dispose();
    _s3RegionCtrl.dispose();
    _s3AkCtrl.dispose();
    _s3SkCtrl.dispose();
    _s3PrefixCtrl.dispose();
    _davUrlCtrl.dispose();
    _davUserCtrl.dispose();
    _davPassCtrl.dispose();
    _davPrefixCtrl.dispose();
    super.dispose();
  }

  CloudSyncConfig _buildDraft() {
    final prev = ref.read(settingsProvider).cloudSync;
    return prev.copyWith(
      enabled: _enabled,
      protocol: _protocol,
      s3Endpoint: _s3EndpointCtrl.text.trim(),
      s3Bucket: _s3BucketCtrl.text.trim(),
      s3Region: _s3RegionCtrl.text.trim().isEmpty ? 'auto' : _s3RegionCtrl.text.trim(),
      s3AccessKeyId: _s3AkCtrl.text.trim(),
      s3SecretAccessKey: _s3SkCtrl.text.trim(),
      s3Prefix: _s3PrefixCtrl.text.trim(),
      s3PathStyle: _s3PathStyle,
      webdavUrl: _davUrlCtrl.text.trim(),
      webdavUsername: _davUserCtrl.text.trim(),
      webdavPassword: _davPassCtrl.text,
      webdavPrefix: _davPrefixCtrl.text.trim(),
      syncConfigs: _syncConfigs,
      syncTasksAndImages: _syncTasksAndImages,
      autoSyncOnStartup: _autoSyncOnStartup,
      concurrency: _concurrency,
    );
  }

  bool _hasUnsavedChanges() {
    final saved = ref.read(settingsProvider).cloudSync;
    final draft = _buildDraft();
    return draft.toJson().toString() != saved.toJson().toString();
  }

  Future<void> _save({bool popAfter = true}) async {
    final current = ref.read(settingsProvider);
    await ref
        .read(settingsProvider.notifier)
        .updateSettings(current.copyWith(cloudSync: _buildDraft()));
    if (!mounted) return;
    AppToast.success(context, '云同步配置已保存');
    if (popAfter) Navigator.of(context).pop();
  }

  Future<void> _handleBackWithUnsaved() async {
    final action = await ConfirmDialog.showUnsavedChanges(
      context,
      title: '保存云同步配置？',
      content: '当前云同步配置尚未保存，离开前是否保存？',
    );
    if (!mounted) return;
    if (action == UnsavedAction.save) {
      await _save(popAfter: true);
    } else if (action == UnsavedAction.discard) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _testConnection() async {
    setState(() => _testing = true);
    try {
      final cfg = _buildDraft().copyWith(enabled: true);
      await ref.read(cloudSyncServiceProvider).testConnection(cfg);
      if (mounted) AppToast.success(context, '云存储连接读写测试成功');
    } catch (e) {
      if (mounted) AppToast.error(context, '连接失败：$e');
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _syncNow() async {
    final cfg = _buildDraft().copyWith(enabled: true);
    await _save(popAfter: false);
    final cancel = CancelToken();
    setState(() {
      _syncing = true;
      _syncCancel = cancel;
      _progress = const CloudSyncProgress('准备同步…');
    });
    try {
      final summary = await ref.read(cloudSyncServiceProvider).syncNow(
            cfg,
            cancelToken: cancel,
            onProgress: (p) {
              if (mounted) setState(() => _progress = p);
            },
          );
      await ref.read(settingsProvider.notifier).load();
      await ref.read(tasksProvider.notifier).loadAndRecover();
      await ref.read(agentProvider.notifier).load();
      if (mounted) {
        AppToast.success(
          context,
          '同步完成：上传 ${summary.uploadedImages} 张、下载 ${summary.downloadedImages} 张、合并 ${summary.mergedTasks} 任务',
        );
      }
    } catch (e) {
      if (mounted) AppToast.error(context, '云同步失败：$e');
    } finally {
      if (mounted) {
        setState(() {
          _syncing = false;
          _syncCancel = null;
          _progress = null;
        });
      }
    }
  }

  Future<void> _cleanOrphans() async {
    final ok = await ConfirmDialog.show(
      context,
      title: '清理云端未引用图片',
      content: '将扫描并删除云端不再被任何任务或 Agent 对话引用的残留原图，本机数据不受影响。',
      confirmLabel: '开始清理',
    );
    if (!ok || !mounted) return;
    try {
      final removed = await ref
          .read(cloudSyncServiceProvider)
          .cleanRemoteOrphanImages(_buildDraft().copyWith(enabled: true));
      if (mounted) AppToast.success(context, '已清理 $removed 张云端孤立图片');
    } catch (e) {
      if (mounted) AppToast.error(context, '清理失败：$e');
    }
  }

  Future<void> _clearRemote() async {
    final ok = await ConfirmDialog.show(
      context,
      title: '清空云端数据',
      content: '确定删除云端同步目录下的全部索引与图片吗？（不会删除你本机的数据）',
      confirmLabel: '清空云端',
      destructive: true,
    );
    if (!ok || !mounted) return;
    try {
      final removed = await ref
          .read(cloudSyncServiceProvider)
          .clearRemoteData(_buildDraft().copyWith(enabled: true));
      if (mounted) AppToast.success(context, '已清空云端 $removed 个文件');
    } catch (e) {
      if (mounted) AppToast.error(context, '清空失败：$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final lastSyncAt = ref.watch(settingsProvider).cloudSync.lastSyncAt;
    final lastSyncText = lastSyncAt != null
        ? DateFormat('yyyy-MM-dd HH:mm:ss')
            .format(DateTime.fromMillisecondsSinceEpoch(lastSyncAt))
        : '尚未同步';

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_hasUnsavedChanges()) {
          _handleBackWithUnsaved();
        } else {
          Navigator.of(context).pop();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('云同步 (S3 / WebDAV)'),
          actions: [
            FilledButton(
              onPressed: () => _save(popAfter: true),
              child: const Text('保存', maxLines: 1, softWrap: false),
            ),
            const SizedBox(width: 12),
          ],
        ),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          children: [
            Card(
              margin: EdgeInsets.zero,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                child: Column(
                  children: [
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('启用多设备增量云同步'),
                      subtitle: Text('上次同步：$lastSyncText'),
                      value: _enabled,
                      onChanged: (v) => setState(() => _enabled = v),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('包含任务、收藏夹、Agent 与图片'),
                      subtitle: const Text('图片按 SHA-256 哈希增量去重传输'),
                      value: _syncTasksAndImages,
                      onChanged: (v) => setState(() => _syncTasksAndImages = v),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('包含配置（含 API Key 与偏好）'),
                      subtitle: const Text('默认关闭，仅在受信任私有存储中建议开启'),
                      value: _syncConfigs,
                      onChanged: (v) => setState(() => _syncConfigs = v),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('启动时自动同步'),
                      value: _autoSyncOnStartup,
                      onChanged: (v) => setState(() => _autoSyncOnStartup = v),
                    ),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('传输并发数'),
                      trailing: DropdownButton<int>(
                        value: _concurrency,
                        underline: const SizedBox.shrink(),
                        items: [
                          for (final n in [1, 2, 4, 6, 8, 12, 16])
                            DropdownMenuItem(value: n, child: Text('$n 并发')),
                        ],
                        onChanged: (v) {
                          if (v != null) setState(() => _concurrency = v);
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 14),

            DropdownButtonFormField<CloudSyncProtocol>(
              initialValue: _protocol,
              decoration: const InputDecoration(labelText: '存储协议'),
              items: const [
                DropdownMenuItem(
                  value: CloudSyncProtocol.s3,
                  child: Text('S3 兼容存储 (R2 / S3 / OSS / COS / MinIO)'),
                ),
                DropdownMenuItem(
                  value: CloudSyncProtocol.webdav,
                  child: Text('WebDAV (Alist / Nextcloud / 坚果云)'),
                ),
              ],
              onChanged: (v) {
                if (v != null) setState(() => _protocol = v);
              },
            ),
            const SizedBox(height: 12),

            if (_protocol == CloudSyncProtocol.s3) ...[
              TextField(
                controller: _s3EndpointCtrl,
                decoration: const InputDecoration(
                  labelText: 'S3 Endpoint',
                  hintText: 'https://<account>.r2.cloudflarestorage.com',
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    flex: 6,
                    child: TextField(
                      controller: _s3BucketCtrl,
                      decoration: const InputDecoration(labelText: 'Bucket 名称'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 4,
                    child: TextField(
                      controller: _s3RegionCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Region',
                        hintText: 'auto',
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _s3AkCtrl,
                decoration: const InputDecoration(labelText: 'Access Key ID'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _s3SkCtrl,
                obscureText: _obscureSecret,
                decoration: InputDecoration(
                  labelText: 'Secret Access Key',
                  suffixIcon: IconButton(
                    icon: Icon(
                      _obscureSecret
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                    ),
                    onPressed: () => setState(() => _obscureSecret = !_obscureSecret),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _s3PrefixCtrl,
                decoration: const InputDecoration(
                  labelText: '目录前缀（可选）',
                  hintText: 'ai-draw-playground',
                ),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('使用 Path-Style 路径风格'),
                subtitle: const Text('Cloudflare R2 / MinIO 推荐开启'),
                value: _s3PathStyle,
                onChanged: (v) => setState(() => _s3PathStyle = v),
              ),
            ] else ...[
              TextField(
                controller: _davUrlCtrl,
                decoration: const InputDecoration(
                  labelText: 'WebDAV 地址',
                  hintText: 'https://dav.jianguoyun.com/dav',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _davUserCtrl,
                decoration: const InputDecoration(labelText: '用户名'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _davPassCtrl,
                obscureText: _obscureSecret,
                decoration: InputDecoration(
                  labelText: '应用密码',
                  suffixIcon: IconButton(
                    icon: Icon(
                      _obscureSecret
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                    ),
                    onPressed: () => setState(() => _obscureSecret = !_obscureSecret),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _davPrefixCtrl,
                decoration: const InputDecoration(
                  labelText: '同步子目录',
                  hintText: 'ai-draw-playground',
                ),
              ),
            ],

            const SizedBox(height: 16),
            if (_syncing && _progress != null) ...[
              Card(
                margin: const EdgeInsets.only(bottom: 12),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              _progress!.stage,
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          TextButton(
                            onPressed: () => _syncCancel?.cancel('用户取消同步'),
                            child: const Text('取消'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      LinearProgressIndicator(
                        value: _progress!.total > 0
                            ? _progress!.current / _progress!.total
                            : null,
                      ),
                    ],
                  ),
                ),
              ),
            ],

            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: (_testing || _syncing) ? null : _testConnection,
                    icon: const Icon(Icons.wifi_tethering_rounded, size: 17),
                    label: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        _testing ? '测试中…' : '测试连接',
                        maxLines: 1,
                        softWrap: false,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: (_testing || _syncing) ? null : _syncNow,
                    icon: const Icon(Icons.sync_rounded, size: 17),
                    label: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        _syncing ? '同步中…' : '立即同步',
                        maxLines: 1,
                        softWrap: false,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: (_testing || _syncing) ? null : _cleanOrphans,
                    child: const FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text('清理孤立图', maxLines: 1, softWrap: false),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: theme.colorScheme.error,
                    ),
                    onPressed: (_testing || _syncing) ? null : _clearRemote,
                    child: const FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text('清空云端', maxLines: 1, softWrap: false),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
