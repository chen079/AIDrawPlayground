import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../models/cloud_sync_config.dart';
import '../../services/cloud_sync_service.dart';
import '../../services/lan_sync_service.dart';
import '../../state/agent_controller.dart';
import '../../state/lan_sync_host_provider.dart';
import '../../state/reference_assets_controller.dart';
import '../../state/services_provider.dart';
import '../../state/tasks_controller.dart';
import '../widgets/app_toast.dart';
import '../widgets/confirm_dialog.dart';

/// 多设备增量同步页：支持 S3 / WebDAV 云同步 与 局域网 Wi-Fi 高速双向直连同步，
/// 完整覆盖画廊（任务、收藏夹、Agent 与图片）、角色与风格资产库（含电脑直连文件夹桥接）及可选配置。
class CloudSyncScreen extends ConsumerStatefulWidget {
  const CloudSyncScreen({super.key});

  @override
  ConsumerState<CloudSyncScreen> createState() => _CloudSyncScreenState();
}

class _CloudSyncScreenState extends ConsumerState<CloudSyncScreen> {
  int _modeTab = 0; // 0 = 云同步 (S3 / WebDAV), 1 = 局域网直连 (LAN)

  late bool _enabled;
  late CloudSyncProtocol _protocol;
  late TextEditingController _s3EndpointCtrl;
  late TextEditingController _s3BucketCtrl;
  late TextEditingController _s3RegionCtrl;
  late TextEditingController _s3AkCtrl;
  late TextEditingController _s3SkCtrl;
  late TextEditingController _s3PrefixCtrl;
  late TextEditingController _s3PublicUrlCtrl;
  late bool _s3PathStyle;

  late TextEditingController _davUrlCtrl;
  late TextEditingController _davUserCtrl;
  late TextEditingController _davPassCtrl;
  late TextEditingController _davPrefixCtrl;

  late bool _syncConfigs;
  late bool _syncTasksAndImages;
  late bool _syncAssetLibraries;
  late AssetSyncMode _assetSyncMode;
  late bool _autoSyncOnStartup;
  late int _concurrency;

  // 局域网直连状态
  late TextEditingController _lanHostCtrl;
  late TextEditingController _lanPortCtrl;
  late TextEditingController _lanPinCtrl;
  List<String> _localIps = const [];
  String? _hostLog;
  bool _startingLanServer = false;
  bool _lanPinging = false;
  bool _lanSyncing = false;
  CloudSyncProgress? _lanProgress;
  CancelToken? _lanCancel;
  StreamSubscription<CloudSyncSummary>? _lanHostSyncSub;
  StreamSubscription<String>? _lanHostLogSub;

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
    _s3PublicUrlCtrl = TextEditingController(text: c.s3PublicUrl);
    _s3PathStyle = c.s3PathStyle;

    _davUrlCtrl = TextEditingController(text: c.webdavUrl);
    _davUserCtrl = TextEditingController(text: c.webdavUsername);
    _davPassCtrl = TextEditingController(text: c.webdavPassword);
    _davPrefixCtrl = TextEditingController(text: c.webdavPrefix);

    _syncConfigs = c.syncConfigs;
    _syncTasksAndImages = c.syncTasksAndImages;
    _syncAssetLibraries = c.syncAssetLibraries;
    _assetSyncMode = c.assetSyncMode;
    _autoSyncOnStartup = c.autoSyncOnStartup;
    _concurrency = c.concurrency;

    _lanHostCtrl = TextEditingController(text: c.lastLanHost);
    _lanPortCtrl = TextEditingController(text: '${c.lastLanPort}');
    _lanPinCtrl = TextEditingController();

    _loadLocalIps();
    final lan = ref.read(lanSyncServiceProvider);
    _lanHostLogSub = lan.hostLogStream.listen((msg) {
      if (mounted) setState(() => _hostLog = msg);
    });
    _lanHostSyncSub = lan.hostSyncStream.listen((summary) {
      if (mounted) {
        AppToast.success(
          context,
          '收到局域网同步：画廊 ${summary.mergedTasks} 任务 · 资产库 ${summary.mergedAssetLibraries} 库',
        );
      }
    });
  }

  Future<void> _loadLocalIps() async {
    final ips = await LanSyncService.listLocalLanIps();
    if (mounted) setState(() => _localIps = ips);
  }

  @override
  void dispose() {
    _lanHostSyncSub?.cancel();
    _lanHostLogSub?.cancel();
    _syncCancel?.cancel();
    _lanCancel?.cancel();
    _s3EndpointCtrl.dispose();
    _s3BucketCtrl.dispose();
    _s3RegionCtrl.dispose();
    _s3AkCtrl.dispose();
    _s3SkCtrl.dispose();
    _s3PrefixCtrl.dispose();
    _s3PublicUrlCtrl.dispose();
    _davUrlCtrl.dispose();
    _davUserCtrl.dispose();
    _davPassCtrl.dispose();
    _davPrefixCtrl.dispose();
    _lanHostCtrl.dispose();
    _lanPortCtrl.dispose();
    _lanPinCtrl.dispose();
    super.dispose();
  }

  CloudSyncConfig _buildDraft() {
    final prev = ref.read(settingsProvider).cloudSync;
    final parsedPort = int.tryParse(_lanPortCtrl.text.trim()) ?? prev.lastLanPort;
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
      s3PublicUrl: _s3PublicUrlCtrl.text.trim(),
      webdavUrl: _davUrlCtrl.text.trim(),
      webdavUsername: _davUserCtrl.text.trim(),
      webdavPassword: _davPassCtrl.text,
      webdavPrefix: _davPrefixCtrl.text.trim(),
      syncConfigs: _syncConfigs,
      syncTasksAndImages: _syncTasksAndImages,
      syncAssetLibraries: _syncAssetLibraries,
      assetSyncMode: _assetSyncMode,
      autoSyncOnStartup: _autoSyncOnStartup,
      concurrency: _concurrency,
      lastLanHost: _lanHostCtrl.text.trim(),
      lastLanPort: parsedPort.clamp(1024, 65535),
    );
  }

  bool _hasUnsavedChanges() {
    final saved = ref.read(settingsProvider).cloudSync;
    final draft = _buildDraft();
    return draft.toJson().toString() != saved.toJson().toString();
  }

  Future<void> _save({bool popAfter = true}) async {
    final current = ref.read(settingsProvider);
    final draft = _buildDraft();
    await ref
        .read(settingsProvider.notifier)
        .updateSettings(current.copyWith(cloudSync: draft));
    ref.read(lanSyncServiceProvider).updateServerOptions(draft);
    if (!mounted) return;
    AppToast.success(context, '多端同步配置已保存');
    if (popAfter) Navigator.of(context).pop();
  }

  Future<void> _reloadAllProvidersAfterSync() async {
    ref.read(imageHostServiceProvider).invalidateMemoryCache();
    await ref.read(imageStoreProvider).warmup();
    await ref.read(settingsProvider.notifier).load();
    await ref.read(tasksProvider.notifier).loadAndRecover();
    await ref.read(referenceAssetsProvider.notifier).load();
    await ref.read(agentProvider.notifier).load();
    await ref.read(tagAutocompleteServiceProvider).reloadUsageCounts();
  }

  Future<void> _handleBackWithUnsaved() async {
    final action = await ConfirmDialog.showUnsavedChanges(
      context,
      title: '保存多端同步配置？',
      content: '当前同步配置尚未保存，离开前是否保存？',
    );
    if (!mounted) return;
    if (action == UnsavedAction.save) {
      await _save(popAfter: true);
    } else if (action == UnsavedAction.discard) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _copyCloudConfigCode() async {
    final code = CloudSyncService.encodeCloudConfigShareCode(_buildDraft());
    await Clipboard.setData(ClipboardData(text: code));
    if (mounted) {
      AppToast.success(
        context,
        '已复制云同步配置口令，可在另一台设备一键粘贴导入',
        icon: Icons.copy_rounded,
      );
    }
  }

  Future<void> _pasteCloudConfigCode() async {
    final clip = await Clipboard.getData(Clipboard.kTextPlain);
    final parsed = CloudSyncService.decodeCloudConfigShareCode(clip?.text ?? '');
    if (!mounted) return;
    if (parsed == null) {
      AppToast.info(context, '剪贴板中未检测到有效的云同步配置口令 (aidraw-cloud://…)');
      return;
    }
    setState(() {
      _enabled = true;
      _protocol = parsed.protocol;
      _s3EndpointCtrl.text = parsed.s3Endpoint;
      _s3BucketCtrl.text = parsed.s3Bucket;
      _s3RegionCtrl.text = parsed.s3Region;
      _s3AkCtrl.text = parsed.s3AccessKeyId;
      _s3SkCtrl.text = parsed.s3SecretAccessKey;
      _s3PrefixCtrl.text = parsed.s3Prefix;
      _s3PublicUrlCtrl.text = parsed.s3PublicUrl;
      _s3PathStyle = parsed.s3PathStyle;
      _davUrlCtrl.text = parsed.webdavUrl;
      _davUserCtrl.text = parsed.webdavUsername;
      _davPassCtrl.text = parsed.webdavPassword;
      _davPrefixCtrl.text = parsed.webdavPrefix;
      _syncConfigs = parsed.syncConfigs;
      _syncTasksAndImages = parsed.syncTasksAndImages;
      _syncAssetLibraries = parsed.syncAssetLibraries;
      _assetSyncMode = parsed.assetSyncMode;
      _autoSyncOnStartup = parsed.autoSyncOnStartup;
      _concurrency = parsed.concurrency;
    });
    AppToast.success(context, '已自动填入云同步配置，请点击「保存」或直接「立即同步」');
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
    if (!cfg.syncTasksAndImages && !cfg.syncAssetLibraries && !cfg.syncConfigs) {
      AppToast.info(context, '请至少开启一项同步内容（画廊、资产库或配置）');
      return;
    }
    await _save(popAfter: false);
    final cancel = CancelToken();
    setState(() {
      _syncing = true;
      _syncCancel = cancel;
      _progress = const CloudSyncProgress('准备云同步…');
    });
    try {
      final summary = await ref.read(cloudSyncServiceProvider).syncNow(
            cfg,
            cancelToken: cancel,
            onProgress: (p) {
              if (mounted) setState(() => _progress = p);
            },
          );
      await _reloadAllProvidersAfterSync();
      if (mounted) {
        if (summary.missingRemoteImages > 0) {
          AppToast.info(
            context,
            '云同步完成（上传 ${summary.uploadedImages} 张 · 下载 ${summary.downloadedImages} 张），但有 ${summary.missingRemoteImages} 张图片云端缺失，请先在原图设备选择「同步全部资产图」并执行同步',
          );
        } else {
          final cacheTip = summary.cachedDirectUrls > 0
              ? ' · 已缓存 ${summary.cachedDirectUrls} 条直链'
              : '';
          final cfgTip = summary.settingsUpdated ? ' · 配置已更新' : '';
          AppToast.success(
            context,
            '云同步完成：画廊 ${summary.mergedTasks} 任务 · 资产库 ${summary.mergedAssetLibraries} 库 · 上传 ${summary.uploadedImages} 张 · 下载 ${summary.downloadedImages} 张$cfgTip$cacheTip',
          );
        }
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

  Future<void> _forceOverwriteLocal() async {
    final cfg = _buildDraft().copyWith(enabled: true);
    if (!cfg.isConfigured) {
      AppToast.info(context, '请先填写完整的云存储配置');
      return;
    }
    final ok = await ConfirmDialog.show(
      context,
      title: '强制用云端覆盖本地？',
      content: '此操作将用云端数据完全替换本机的全部画廊任务、收藏夹、Agent 对话、角色/风格资产库及套组${cfg.syncConfigs ? '与全部应用配置' : ''}，'
          '并清除本机独有但云端不存在的数据（不会删除电脑关联文件夹中的原始文件，也不会修改云端数据）。\n\n确定继续吗？',
      confirmLabel: '确认强制覆盖',
      destructive: true,
    );
    if (!ok || !mounted) return;

    await _save(popAfter: false);
    final cancel = CancelToken();
    setState(() {
      _syncing = true;
      _syncCancel = cancel;
      _progress = const CloudSyncProgress('准备从云端强制覆盖本地…');
    });
    try {
      final summary = await ref
          .read(cloudSyncServiceProvider)
          .forceOverwriteFromCloud(
            cfg,
            cancelToken: cancel,
            onProgress: (p) {
              if (mounted) setState(() => _progress = p);
            },
          );
      await _reloadAllProvidersAfterSync();
      if (mounted) {
        if (summary.missingRemoteImages > 0) {
          AppToast.info(
            context,
            '已用云端覆盖本地：画廊 ${summary.mergedTasks} 任务 · 资产库 ${summary.mergedAssetLibraries} 库 · 下载 ${summary.downloadedImages} 张（有 ${summary.missingRemoteImages} 张图片云端缺失）',
          );
        } else {
          final cacheTip = summary.cachedDirectUrls > 0
              ? ' · 已缓存 ${summary.cachedDirectUrls} 条直链'
              : '';
          final cfgTip = summary.settingsUpdated ? ' · 配置已覆盖' : '';
          AppToast.success(
            context,
            '已强制用云端覆盖本地：画廊 ${summary.mergedTasks} 任务 · 资产库 ${summary.mergedAssetLibraries} 库 (${summary.mergedAssetItems} 图) · 下载 ${summary.downloadedImages} 张$cfgTip$cacheTip',
          );
        }
      }
    } catch (e) {
      if (mounted) AppToast.error(context, '强制覆盖失败：$e');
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
      content: '将扫描并删除云端不再被任何画廊任务、Agent 对话或资产库引用的残留原图，本机数据不受影响。',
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

  Future<void> _toggleLanServer() async {
    final lan = ref.read(lanSyncServiceProvider);
    if (lan.isServerRunning) {
      await lan.stopServer();
      if (mounted) {
        setState(() => _hostLog = '局域网同步服务已停止');
      }
      return;
    }

    setState(() => _startingLanServer = true);
    try {
      // 使用根级生命周期的刷新回调，确保离开本页后局域网后台同步仍能安全刷新全部内存状态而不会抛 StateError
      final rootRefresh = ref.read(syncProvidersRefreshProvider);
      final res = await lan.startServer(
        syncOptions: _buildDraft(),
        onHostSynced: (_) => rootRefresh(),
      );
      if (mounted) {
        setState(() => _localIps = res.ips);
      }
    } catch (e) {
      if (mounted) AppToast.error(context, '启动局域网服务失败：$e');
    } finally {
      if (mounted) setState(() => _startingLanServer = false);
    }
  }

  Future<void> _pasteLanPairingCode() async {
    final clip = await Clipboard.getData(Clipboard.kTextPlain);
    final parsed = LanSyncService.parsePairingCode(clip?.text ?? '');
    if (!mounted) return;
    if (parsed == null) {
      AppToast.info(context, '剪贴板中未检测到局域网配对口令 (aidraw-lan://…)');
      return;
    }
    setState(() {
      _lanHostCtrl.text = parsed.host;
      _lanPortCtrl.text = '${parsed.port}';
      if (parsed.pin.isNotEmpty) {
        _lanPinCtrl.text = parsed.pin;
      }
    });
    AppToast.success(context, '已填入局域网地址 ${parsed.host}:${parsed.port}');
  }

  Future<void> _pingLanPeer() async {
    final host = _lanHostCtrl.text.trim();
    final port = int.tryParse(_lanPortCtrl.text.trim()) ?? LanSyncService.defaultPort;
    final pin = _lanPinCtrl.text.trim();
    if (host.isEmpty || pin.isEmpty) {
      AppToast.info(context, '请填写对端局域网 IP 与 6 位配对码');
      return;
    }
    setState(() => _lanPinging = true);
    try {
      final info = await ref.read(lanSyncServiceProvider).pingHost(
            host: host,
            port: port,
            pin: pin,
          );
      if (mounted) {
        AppToast.success(
          context,
          '连接成功：${info.hostName} (${info.platform}) · ${info.taskCount} 任务 · ${info.libraryCount} 资产库',
        );
      }
    } catch (e) {
      if (mounted) AppToast.error(context, '连接失败：$e');
    } finally {
      if (mounted) setState(() => _lanPinging = false);
    }
  }

  Future<void> _syncLanNow() async {
    final host = _lanHostCtrl.text.trim();
    final port = int.tryParse(_lanPortCtrl.text.trim()) ?? LanSyncService.defaultPort;
    final pin = _lanPinCtrl.text.trim();
    if (host.isEmpty || pin.isEmpty) {
      AppToast.info(context, '请先填写对端局域网 IP 与 6 位配对码（或粘贴配对口令）');
      return;
    }
    final cfg = _buildDraft();
    if (!cfg.syncTasksAndImages && !cfg.syncAssetLibraries && !cfg.syncConfigs) {
      AppToast.info(context, '请至少开启一项同步内容（画廊、资产库或配置）');
      return;
    }
    // 记住最近一次局域网地址方便下次一键重连
    final curSettings = ref.read(settingsProvider);
    await ref.read(settingsProvider.notifier).updateSettings(
          curSettings.copyWith(cloudSync: cfg),
        );

    final cancel = CancelToken();
    setState(() {
      _lanSyncing = true;
      _lanCancel = cancel;
      _lanProgress = const CloudSyncProgress('正在连接局域网设备…');
    });
    try {
      final summary = await ref.read(lanSyncServiceProvider).syncWithHost(
            host: host,
            port: port,
            pin: pin,
            config: cfg,
            cancelToken: cancel,
            onProgress: (p) {
              if (mounted) setState(() => _lanProgress = p);
            },
          );
      await _reloadAllProvidersAfterSync();
      if (mounted) {
        if (summary.missingRemoteImages > 0) {
          AppToast.info(
            context,
            '局域网同步完成（上传 ${summary.uploadedImages} 张 · 下载 ${summary.downloadedImages} 张），但有 ${summary.missingRemoteImages} 张图片在对端不存在，请检查原图设备文件是否完整',
          );
        } else {
          AppToast.success(
            context,
            '局域网双向同步完成：画廊 ${summary.mergedTasks} 任务 · 资产库 ${summary.mergedAssetLibraries} 库 · 上传 ${summary.uploadedImages} 张 · 下载 ${summary.downloadedImages} 张',
          );
        }
      }
    } catch (e) {
      if (mounted) AppToast.error(context, '局域网同步失败：$e');
    } finally {
      if (mounted) {
        setState(() {
          _lanSyncing = false;
          _lanCancel = null;
          _lanProgress = null;
        });
      }
    }
  }

  Widget _buildSyncScopeCard(ThemeData theme) {
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('同步画廊（任务、收藏夹、Agent 与图片）'),
              subtitle: const Text('图片按 SHA-256 内容哈希增量去重传输'),
              value: _syncTasksAndImages,
              onChanged: (v) {
                setState(() => _syncTasksAndImages = v);
                ref.read(lanSyncServiceProvider).updateServerOptions(_buildDraft());
              },
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('同步角色与风格资产库（含跨库套组）'),
              subtitle: const Text('电脑直连文件夹与手机资产库自动同名归并、双向互通'),
              value: _syncAssetLibraries,
              onChanged: (v) {
                setState(() => _syncAssetLibraries = v);
                ref.read(lanSyncServiceProvider).updateServerOptions(_buildDraft());
              },
            ),
            if (_syncAssetLibraries)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    ChoiceChip(
                      label: const Text('同步全部资产图（完整镜像）',
                          style: TextStyle(fontSize: 12)),
                      selected: _assetSyncMode == AssetSyncMode.all,
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) {
                        setState(() => _assetSyncMode = AssetSyncMode.all);
                        ref
                            .read(lanSyncServiceProvider)
                            .updateServerOptions(_buildDraft());
                      },
                    ),
                    ChoiceChip(
                      label: const Text('仅同步勾选的参考图（省空间）',
                          style: TextStyle(fontSize: 12)),
                      selected: _assetSyncMode == AssetSyncMode.pinnedOnly,
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) {
                        setState(() => _assetSyncMode = AssetSyncMode.pinnedOnly);
                        ref
                            .read(lanSyncServiceProvider)
                            .updateServerOptions(_buildDraft());
                      },
                    ),
                  ],
                ),
              ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('全平台配置同步（含 API / 图床 / 资产库设置）'),
              subtitle: const Text(
                '按最新修改时间双向同步 API 与自定义供应商、图床直链、Agent、提示词补全偏好、外观及每个资产库设置（仅在私有云或受信任局域网建议开启）',
              ),
              value: _syncConfigs,
              onChanged: (v) {
                setState(() => _syncConfigs = v);
                ref.read(lanSyncServiceProvider).updateServerOptions(_buildDraft());
              },
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildCloudTab(ThemeData theme, String lastSyncText) {
    return [
      Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          child: Column(
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('启用云端增量同步 (S3 / WebDAV)'),
                subtitle: Text('上次同步：$lastSyncText'),
                value: _enabled,
                onChanged: (v) => setState(() => _enabled = v),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('启动时自动云同步'),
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
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _copyCloudConfigCode,
                        icon: const Icon(Icons.copy_rounded, size: 15),
                        label: const FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text('复制云配置口令', maxLines: 1, softWrap: false),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _pasteCloudConfigCode,
                        icon: const Icon(Icons.content_paste_rounded, size: 15),
                        label: const FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text('粘贴导入配置', maxLines: 1, softWrap: false),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      const SizedBox(height: 12),

      DropdownButtonFormField<CloudSyncProtocol>(
        initialValue: _protocol,
        isExpanded: true,
        decoration: const InputDecoration(labelText: '存储协议'),
        items: const [
          DropdownMenuItem(
            value: CloudSyncProtocol.s3,
            child: Text(
              'S3 兼容存储 (R2 / S3 / OSS / COS / MinIO)',
              overflow: TextOverflow.ellipsis,
            ),
          ),
          DropdownMenuItem(
            value: CloudSyncProtocol.webdav,
            child: Text(
              'WebDAV (Alist / Nextcloud / 坚果云 / NAS)',
              overflow: TextOverflow.ellipsis,
            ),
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
        const SizedBox(height: 10),
        TextField(
          controller: _s3PublicUrlCtrl,
          decoration: const InputDecoration(
            labelText: '同步桶公网域名（不建议填写，请保持同步桶私有）',
            hintText: '留空最安全；图床请到「图床直链配置」单独指定公开 Bucket',
            helperText: '为防止 manifest.json 与历史配置暴露，建议同步桶保持私有，并在图床设置中配置独立公开 Bucket',
            helperMaxLines: 2,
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
      if (_syncing && _progress != null)
        _buildProgressCard(
          progress: _progress!,
          onCancel: () => _syncCancel?.cancel('用户取消同步'),
        ),

      Row(
        children: [
          Expanded(
            child: FilledButton.icon(
              onPressed: (_testing || _syncing) ? null : _syncNow,
              icon: const Icon(Icons.sync_rounded, size: 17),
              label: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  _syncing ? '同步中…' : '立即云同步',
                  maxLines: 1,
                  softWrap: false,
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: theme.colorScheme.error,
                side: BorderSide(
                  color: theme.colorScheme.error.withValues(alpha: 0.55),
                ),
              ),
              onPressed: (_testing || _syncing) ? null : _forceOverwriteLocal,
              icon: const Icon(Icons.cloud_download_outlined, size: 17),
              label: const FittedBox(
                fit: BoxFit.scaleDown,
                child: Text('强制覆盖', maxLines: 1, softWrap: false),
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
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              onPressed: (_testing || _syncing) ? null : _testConnection,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  _testing ? '测试中…' : '测试连接',
                  maxLines: 1,
                  softWrap: false,
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: OutlinedButton(
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              onPressed: (_testing || _syncing) ? null : _cleanOrphans,
              child: const FittedBox(
                fit: BoxFit.scaleDown,
                child: Text('清理孤立图', maxLines: 1, softWrap: false),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: OutlinedButton(
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8),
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
    ];
  }

  List<Widget> _buildLanTab(ThemeData theme) {
    final lan = ref.watch(lanSyncServiceProvider);
    final running = lan.isServerRunning;
    final port = lan.listeningPort ?? LanSyncService.defaultPort;
    final pin = lan.activePin ?? '';
    final primaryIp = _localIps.isNotEmpty ? _localIps.first : '127.0.0.1';
    final pairingCode = running
        ? LanSyncService.encodePairingCode(host: primaryIp, port: port, pin: pin)
        : '';

    return [
      // 1. 作为主机等待另一台设备连接
      Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.router_outlined, size: 19),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          '方式 A：开启本机局域网同步服务',
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 14,
                          ),
                        ),
                        Text(
                          '无需云盘与公网，同 Wi-Fi 下手机与电脑高速双向互传画廊与资产库',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: running
                    ? OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: theme.colorScheme.error,
                        ),
                        onPressed: _toggleLanServer,
                        icon: const Icon(Icons.stop_circle_outlined, size: 18),
                        label: const Text('停止局域网同步服务'),
                      )
                    : FilledButton.icon(
                        onPressed: _startingLanServer ? null : _toggleLanServer,
                        icon: const Icon(Icons.play_circle_outline_rounded, size: 18),
                        label: Text(_startingLanServer ? '正在启动…' : '开启本机同步服务'),
                      ),
              ),
              if (running) ...[
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: theme.dividerColor),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(
                            '6 位配对码：',
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                          SelectableText(
                            pin,
                            style: theme.textTheme.titleLarge?.copyWith(
                              fontWeight: FontWeight.w800,
                              letterSpacing: 3,
                            ),
                          ),
                          const Spacer(),
                          FilledButton.tonalIcon(
                            style: FilledButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(horizontal: 10),
                            ),
                            onPressed: () async {
                              await Clipboard.setData(
                                ClipboardData(text: pairingCode),
                              );
                              if (mounted) {
                                AppToast.success(context, '已复制配对口令');
                              }
                            },
                            icon: const Icon(Icons.copy_rounded, size: 14),
                            label: const Text('复制口令', maxLines: 1, softWrap: false),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        _localIps.isEmpty
                            ? '监听端口：$port（请确保已连接同一 Wi-Fi / 局域网）'
                            : '本机局域网地址：${_localIps.map((ip) => '$ip:$port').join('  /  ')}',
                        style: theme.textTheme.bodySmall,
                      ),
                      if (_hostLog != null) ...[
                        const SizedBox(height: 6),
                        Text(
                          '状态：$_hostLog',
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
            ],
          ),
        ),
      ),
      const SizedBox(height: 12),

      // 2. 作为客户端连接另一台已开启服务的设备
      Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.devices_rounded, size: 19),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      '方式 B：连接另一台设备双向同步',
                      style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                    ),
                  ),
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    onPressed: _pasteLanPairingCode,
                    icon: const Icon(Icons.content_paste_rounded, size: 15),
                    label: const Text('粘贴口令', maxLines: 1, softWrap: false),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    flex: 7,
                    child: TextField(
                      controller: _lanHostCtrl,
                      decoration: const InputDecoration(
                        labelText: '对端局域网 IP',
                        hintText: '例如 192.168.1.8',
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 3,
                    child: TextField(
                      controller: _lanPortCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: '端口',
                        hintText: '47921',
                        isDense: true,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _lanPinCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: '6 位配对码',
                  hintText: '输入另一台设备上显示的 6 位数字',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 12),
              if (_lanSyncing && _lanProgress != null)
                _buildProgressCard(
                  progress: _lanProgress!,
                  onCancel: () => _lanCancel?.cancel('用户取消局域网同步'),
                ),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: (_lanPinging || _lanSyncing) ? null : _pingLanPeer,
                      icon: const Icon(Icons.wifi_find_rounded, size: 17),
                      label: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          _lanPinging ? '探测中…' : '测试连接',
                          maxLines: 1,
                          softWrap: false,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: (_lanPinging || _lanSyncing) ? null : _syncLanNow,
                      icon: const Icon(Icons.sync_alt_rounded, size: 17),
                      label: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          _lanSyncing ? '同步中…' : '局域网双向同步',
                          maxLines: 1,
                          softWrap: false,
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
    ];
  }

  Widget _buildProgressCard({
    required CloudSyncProgress progress,
    required VoidCallback onCancel,
  }) {
    return Card(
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
                    progress.stage,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: onCancel,
                  child: const Text('取消'),
                ),
              ],
            ),
            const SizedBox(height: 6),
            LinearProgressIndicator(
              value: progress.total > 0 ? progress.current / progress.total : null,
            ),
          ],
        ),
      ),
    );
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
          title: const Text('多端同步 (云端 & 局域网)'),
          actions: [
            FilledButton(
              onPressed: () => _save(popAfter: true),
              child: const Text('保存', maxLines: 1, softWrap: false),
            ),
            const SizedBox(width: 12),
          ],
        ),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 880),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
              children: [
                // 同步通道切换：云同步 (S3 / WebDAV) | 局域网直连 (Wi-Fi)
                Container(
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    color: theme.cardColor,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: theme.dividerColor),
                  ),
                  child: Row(
                    children: [
                      _SyncModeTab(
                        icon: Icons.cloud_sync_outlined,
                        label: '云同步 (S3 / WebDAV)',
                        selected: _modeTab == 0,
                        onTap: () => setState(() => _modeTab = 0),
                      ),
                      _SyncModeTab(
                        icon: Icons.wifi_rounded,
                        label: '局域网直连 (Wi-Fi)',
                        selected: _modeTab == 1,
                        onTap: () => setState(() => _modeTab = 1),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),

                // 共享同步范围配置（画廊 + 角色资产库 + 可选配置）
                _buildSyncScopeCard(theme),
                const SizedBox(height: 12),

                if (_modeTab == 0)
                  ..._buildCloudTab(theme, lastSyncText)
                else
                  ..._buildLanTab(theme),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SyncModeTab extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _SyncModeTab({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 8),
          decoration: BoxDecoration(
            color: selected
                ? theme.colorScheme.surfaceContainerHighest
                : Colors.transparent,
            borderRadius: BorderRadius.circular(9),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 16,
                color: selected
                    ? theme.colorScheme.onSurface
                    : theme.colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: selected
                        ? theme.colorScheme.onSurface
                        : theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
