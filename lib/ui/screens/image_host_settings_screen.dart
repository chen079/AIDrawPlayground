import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/image_host_config.dart';
import '../../services/image_host_service.dart';
import '../../state/services_provider.dart';
import '../widgets/app_toast.dart';
import '../widgets/confirm_dialog.dart';

/// 图床 API 配置页：支持 Lsky Pro（兰空图床）、Chevereto、SM.MS、ImgBB、EasyImages、CF-ImgBed 与自定义图床
class ImageHostSettingsScreen extends ConsumerStatefulWidget {
  const ImageHostSettingsScreen({super.key});

  @override
  ConsumerState<ImageHostSettingsScreen> createState() =>
      _ImageHostSettingsScreenState();
}

class _ImageHostSettingsScreenState
    extends ConsumerState<ImageHostSettingsScreen> {
  late bool _enabled;
  late String _type;
  late bool _preferUrl;
  late TextEditingController _baseUrlCtrl;
  late TextEditingController _tokenCtrl;
  late TextEditingController _strategyCtrl;
  late TextEditingController _fileFieldCtrl;
  late TextEditingController _authHeaderCtrl;
  late TextEditingController _authPrefixCtrl;
  late TextEditingController _urlPathCtrl;

  bool _obscureToken = true;
  bool _testing = false;
  int _cachedCount = 0;
  String? _testResultUrl;
  String? _testError;

  @override
  void initState() {
    super.initState();
    final cfg = ref.read(settingsProvider).imageHost;
    _enabled = cfg.enabled;
    _type = cfg.type;
    _preferUrl = cfg.preferUrlOverBase64;
    _baseUrlCtrl = TextEditingController(text: cfg.baseUrl);
    _tokenCtrl = TextEditingController(text: cfg.token);
    _strategyCtrl = TextEditingController(text: cfg.strategyId);
    _fileFieldCtrl = TextEditingController(text: cfg.customFileField);
    _authHeaderCtrl = TextEditingController(text: cfg.customAuthHeader);
    _authPrefixCtrl = TextEditingController(text: cfg.customAuthPrefix);
    _urlPathCtrl = TextEditingController(text: cfg.customResponseUrlPath);
    _refreshCacheCount();
  }

  Future<void> _refreshCacheCount() async {
    try {
      final count = await ref.read(imageHostServiceProvider).cachedUrlCount();
      if (mounted) setState(() => _cachedCount = count);
    } catch (_) {}
  }

  Future<void> _clearCache() async {
    final ok = await ConfirmDialog.show(
      context,
      title: '清除直链缓存',
      content: '确定清除本地 $_cachedCount 条图床直链缓存吗？清除后再次引用同张参考图会重新上传。',
      confirmLabel: '清除',
      destructive: true,
    );
    if (!ok) return;
    final cleared = await ref.read(imageHostServiceProvider).clearCache();
    await _refreshCacheCount();
    if (mounted) {
      AppToast.success(context, '已清除 $cleared 条图床直链缓存');
    }
  }

  @override
  void dispose() {
    _baseUrlCtrl.dispose();
    _tokenCtrl.dispose();
    _strategyCtrl.dispose();
    _fileFieldCtrl.dispose();
    _authHeaderCtrl.dispose();
    _authPrefixCtrl.dispose();
    _urlPathCtrl.dispose();
    super.dispose();
  }

  ImageHostConfig _buildConfig() {
    return ImageHostConfig(
      enabled: _enabled,
      type: _type,
      baseUrl: _baseUrlCtrl.text.trim(),
      token: _tokenCtrl.text.trim(),
      strategyId: _strategyCtrl.text.trim(),
      customFileField: _fileFieldCtrl.text.trim().isEmpty
          ? 'file'
          : _fileFieldCtrl.text.trim(),
      customAuthHeader: _authHeaderCtrl.text.trim(),
      customAuthPrefix: _authPrefixCtrl.text,
      customResponseUrlPath: _urlPathCtrl.text.trim().isEmpty
          ? 'data.url'
          : _urlPathCtrl.text.trim(),
      preferUrlOverBase64: _preferUrl,
    );
  }

  bool _hasUnsavedChanges() {
    final saved = ref.read(settingsProvider).imageHost;
    final draft = _buildConfig();
    return draft.enabled != saved.enabled ||
        draft.type != saved.type ||
        draft.baseUrl != saved.baseUrl ||
        draft.token != saved.token ||
        draft.strategyId != saved.strategyId ||
        draft.customFileField != saved.customFileField ||
        draft.customAuthHeader != saved.customAuthHeader ||
        draft.customAuthPrefix != saved.customAuthPrefix ||
        draft.customResponseUrlPath != saved.customResponseUrlPath ||
        draft.preferUrlOverBase64 != saved.preferUrlOverBase64;
  }

  Future<void> _handleBackWithUnsavedCheck() async {
    final action = await ConfirmDialog.showUnsavedChanges(
      context,
      title: '保存图床配置？',
      content: '图床配置已修改但尚未保存，离开前是否保存？',
    );
    if (!mounted) return;
    if (action == UnsavedAction.save) {
      await _save();
    } else if (action == UnsavedAction.discard) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _save() async {
    final cfg = _buildConfig();
    final current = ref.read(settingsProvider);
    await ref
        .read(settingsProvider.notifier)
        .updateSettings(current.copyWith(imageHost: cfg));
    if (mounted) {
      AppToast.success(context, '图床配置已保存');
      Navigator.of(context).pop();
    }
  }

  Future<void> _testUpload() async {
    setState(() {
      _testing = true;
      _testResultUrl = null;
      _testError = null;
    });
    try {
      final cfg = _buildConfig().copyWith(enabled: true);
      final url = await ref.read(imageHostServiceProvider).testConnection(cfg);
      if (mounted) {
        setState(() => _testResultUrl = url);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _testError = '$e');
      }
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  String _urlHint() {
    switch (_type) {
      case ImageHostTypes.lskyPro:
        return 'https://img.example.com（自动补全 /api/v1/upload）';
      case ImageHostTypes.chevereto:
        return 'https://img.example.com（自动补全 /api/1/upload）';
      case ImageHostTypes.easyImages:
        return 'https://img.example.com（自动补全 /api/index.php）';
      case ImageHostTypes.cfImgBed:
        return 'https://your-bed.pages.dev（自动补全 /upload）';
      case ImageHostTypes.smms:
        return 'https://sm.ms/api/v2/upload';
      case ImageHostTypes.imgbb:
        return 'https://api.imgbb.com/1/upload';
      default:
        return 'https://img.example.com/api/upload';
    }
  }

  String _tokenHint() {
    switch (_type) {
      case ImageHostTypes.lskyPro:
        return 'Lsky Pro Token（允许游客上传时可留空）';
      case ImageHostTypes.cfImgBed:
        return 'authCode（未开启鉴权可留空）';
      case ImageHostTypes.smms:
        return 'SM.MS Secret Token';
      case ImageHostTypes.imgbb:
        return 'ImgBB API Key';
      default:
        return 'API Token / Key（无鉴权可留空）';
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final previewEndpoint = () {
      try {
        return ImageHostService.resolveUploadEndpoint(_buildConfig());
      } catch (_) {
        return '未填写地址';
      }
    }();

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
        title: const Text('图床直链配置'),
        actions: [
          FilledButton(
            onPressed: _save,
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
                    title: const Text('启用图床自动上传参考图'),
                    subtitle: const Text(
                      '编辑图像时自动上传本地参考图获取 HTTP 直链，适配仅支持 URL 的供应商',
                    ),
                    value: _enabled,
                    onChanged: (v) => setState(() => _enabled = v),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('优先向所有兼容接口发送图床直链'),
                    subtitle: const Text(
                      '替代大体积 Base64（支持 APIMart / Grok / Seedream / fal / Responses），并按 SHA-256 缓存去重',
                    ),
                    value: _preferUrl,
                    onChanged: (v) => setState(() => _preferUrl = v),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),

          DropdownButtonFormField<String>(
            initialValue: ImageHostTypes.all.contains(_type)
                ? _type
                : ImageHostTypes.lskyPro,
            decoration: const InputDecoration(labelText: '图床类型'),
            items: [
              for (final id in ImageHostTypes.all)
                DropdownMenuItem(
                  value: id,
                  child: Text(ImageHostTypes.displayName(id)),
                ),
            ],
            onChanged: (v) {
              if (v == null) return;
              setState(() {
                _type = v;
                if (v == ImageHostTypes.smms || v == ImageHostTypes.imgbb) {
                  _baseUrlCtrl.text = ImageHostTypes.defaultBaseUrl(v);
                }
                _fileFieldCtrl.text = ImageHostTypes.defaultFieldName(v);
                _urlPathCtrl.text = ImageHostTypes.defaultResponseUrlPath(v);
              });
            },
          ),
          const SizedBox(height: 12),

          TextField(
            controller: _baseUrlCtrl,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: '图床域名或上传接口 URL',
              hintText: _urlHint(),
              helperText: '实际上传地址：$previewEndpoint',
            ),
          ),
          const SizedBox(height: 12),

          TextField(
            controller: _tokenCtrl,
            obscureText: _obscureToken,
            decoration: InputDecoration(
              labelText: 'Token / API Key',
              hintText: _tokenHint(),
              suffixIcon: IconButton(
                icon: Icon(
                  _obscureToken
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                ),
                onPressed: () => setState(() => _obscureToken = !_obscureToken),
              ),
            ),
          ),

          if (_type == ImageHostTypes.lskyPro) ...[
            const SizedBox(height: 12),
            TextField(
              controller: _strategyCtrl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'Lsky Pro 储存策略 ID（可选）',
                hintText: '留空使用账号默认策略，例如 1',
              ),
            ),
          ],

          if (_type == ImageHostTypes.custom) ...[
            const SizedBox(height: 12),
            TextField(
              controller: _fileFieldCtrl,
              decoration: const InputDecoration(
                labelText: 'Multipart 文件字段名',
                hintText: '默认 file（也常见 image / source / smfile）',
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  flex: 6,
                  child: TextField(
                    controller: _authHeaderCtrl,
                    decoration: const InputDecoration(
                      labelText: '鉴权请求头名',
                      hintText: 'Authorization',
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  flex: 4,
                  child: TextField(
                    controller: _authPrefixCtrl,
                    decoration: const InputDecoration(
                      labelText: '前缀',
                      hintText: 'Bearer ',
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _urlPathCtrl,
              decoration: const InputDecoration(
                labelText: '响应 JSON 直链字段路径',
                hintText: '例如 data.links.url 或 data.url',
              ),
            ),
          ],

          const SizedBox(height: 18),
          SizedBox(
            width: double.infinity,
            height: 44,
            child: OutlinedButton.icon(
              onPressed: _testing ? null : _testUpload,
              icon: _testing
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.cloud_upload_outlined, size: 18),
              label: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  _testing ? '正在测试上传…' : '测试上传并获取直链',
                  maxLines: 1,
                  softWrap: false,
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            margin: EdgeInsets.zero,
            child: ListTile(
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
              leading: const Icon(Icons.cached_rounded, size: 20),
              title: Text('本地直链持久化缓存（$_cachedCount 条）',
                  style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
              subtitle: const Text(
                '按图片 SHA-256 持久化保存于 SQLite，重启应用后重新引用不重复上传',
                style: TextStyle(fontSize: 11.5),
              ),
              trailing: TextButton(
                onPressed: _cachedCount > 0 ? _clearCache : null,
                child: const Text('清除', maxLines: 1, softWrap: false),
              ),
            ),
          ),

          if (_testResultUrl != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: theme.cardColor,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.green.withValues(alpha: 0.5)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.check_circle_outline_rounded,
                      color: Colors.green, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          '上传成功，直链如下：',
                          style: TextStyle(
                              fontSize: 12, fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 2),
                        SelectableText(
                          _testResultUrl!,
                          style: const TextStyle(fontSize: 11.5),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: '复制直链',
                    icon: const Icon(Icons.copy_rounded, size: 18),
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: _testResultUrl!));
                      AppToast.success(context, '已复制直链', icon: Icons.copy_rounded);
                    },
                  ),
                ],
              ),
            ),
          ],

          if (_testError != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: theme.colorScheme.errorContainer.withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: theme.colorScheme.error.withValues(alpha: 0.45),
                ),
              ),
              child: SelectableText(
                _testError!,
                style: TextStyle(color: theme.colorScheme.error, fontSize: 12),
              ),
            ),
          ],
        ],
      ),
      ),
    );
  }
}
