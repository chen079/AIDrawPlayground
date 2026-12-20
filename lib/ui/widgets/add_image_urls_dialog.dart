import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';

import '../../domain/image_utils.dart';
import '../../models/task_models.dart';
import '../../providers_api/provider_types.dart';
import 'app_toast.dart';

/// 通过图片直链批量添加参考图弹窗（参考 reference `AddImageUrlsModal`）
class AddImageUrlsDialog extends StatefulWidget {
  final int maxRemaining;
  final Set<String> existingHashes;
  final ValueChanged<InputImageDraft> onImageAdded;

  const AddImageUrlsDialog({
    super.key,
    required this.maxRemaining,
    required this.existingHashes,
    required this.onImageAdded,
  });

  static Future<void> show(
    BuildContext context, {
    required int maxRemaining,
    required Set<String> existingHashes,
    required ValueChanged<InputImageDraft> onImageAdded,
  }) {
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => AddImageUrlsDialog(
        maxRemaining: maxRemaining,
        existingHashes: existingHashes,
        onImageAdded: onImageAdded,
      ),
    );
  }

  @override
  State<AddImageUrlsDialog> createState() => _AddImageUrlsDialogState();
}

class _AddImageUrlsDialogState extends State<AddImageUrlsDialog> {
  static const _uuid = Uuid();
  final TextEditingController _ctrl = TextEditingController();
  bool _loading = false;
  int _done = 0;
  int _total = 0;
  List<({String url, String reason})> _failures = const [];

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _pasteFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (text.isEmpty) {
      if (mounted) AppToast.info(context, '剪贴板为空');
      return;
    }
    setState(() {
      _ctrl.text = _ctrl.text.trim().isEmpty ? text : '${_ctrl.text.trim()}\n$text';
    });
  }

  Future<void> _submit() async {
    if (_loading) return;
    final rawLines = _ctrl.text
        .split('\n')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (rawLines.isEmpty) {
      AppToast.error(context, '请输入至少一条图片链接');
      return;
    }

    final invalid = <String>[];
    for (final line in rawLines) {
      final uri = Uri.tryParse(line);
      if (uri == null ||
          (uri.scheme != 'http' && uri.scheme != 'https') ||
          line.contains(RegExp(r'\s'))) {
        invalid.add(line);
      }
    }
    if (invalid.isNotEmpty) {
      AppToast.error(context, '存在无效的 HTTP/HTTPS 链接，请检查格式');
      setState(() {
        _failures = invalid.map((u) => (url: u, reason: '不是有效的 HTTP/HTTPS 链接')).toList();
      });
      return;
    }

    final urls = rawLines.toSet().toList();
    final seenHashes = Set<String>.from(widget.existingHashes);
    var added = 0;
    var duplicated = 0;
    final failures = <({String url, String reason})>[];

    setState(() {
      _loading = true;
      _done = 0;
      _total = urls.length;
      _failures = const [];
    });

    for (final url in urls) {
      if (added >= widget.maxRemaining) {
        failures.add((url: url, reason: '已达到参考图数量上限'));
        setState(() => _done++);
        continue;
      }
      try {
        final downloaded = await ProviderHttpHelper.downloadImageFromUrl(url);
        final hash = ImageUtils.sha256Hex(downloaded.bytes);
        if (!seenHashes.add(hash)) {
          duplicated++;
        } else {
          widget.onImageAdded(
            InputImageDraft(
              id: _uuid.v4(),
              bytes: downloaded.bytes,
              mimeType: downloaded.mimeType,
            ),
          );
          added++;
        }
      } catch (e) {
        failures.add((url: url, reason: '$e'));
      }
      if (!mounted) return;
      setState(() => _done++);
    }

    if (!mounted) return;
    setState(() {
      _loading = false;
      _failures = failures;
    });

    final parts = <String>[
      if (added > 0) '已添加 $added 张参考图',
      if (duplicated > 0) '跳过 $duplicated 张重复图片',
    ];
    final summary = parts.join('，');

    if (failures.isEmpty) {
      AppToast.success(context, summary.isNotEmpty ? summary : '未添加新图片');
      Navigator.of(context).pop();
      return;
    }

    // 保留失败链接，方便用户修改重试
    _ctrl.text = failures.map((e) => e.url).join('\n');
    AppToast.error(
      context,
      summary.isNotEmpty
          ? '$summary；${failures.length} 条链接失败'
          : '${failures.length} 条链接下载失败',
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: Row(
        children: [
          const Icon(Icons.link_rounded, size: 20),
          const SizedBox(width: 8),
          const Expanded(
            child: Text('通过链接添加参考图', style: TextStyle(fontSize: 17)),
          ),
          TextButton(
            onPressed: _loading ? null : _pasteFromClipboard,
            style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
            child: const Text('粘贴'),
          ),
        ],
      ),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '每行一条图片直链（HTTP/HTTPS），自动下载并去重入库（剩余可添加 ${widget.maxRemaining} 张）。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _ctrl,
                enabled: !_loading,
                minLines: 4,
                maxLines: 8,
                keyboardType: TextInputType.multiline,
                decoration: const InputDecoration(
                  hintText: 'https://example.com/image1.png\nhttps://example.com/image2.jpg',
                  alignLabelWithHint: true,
                ),
              ),
              if (_loading) ...[
                const SizedBox(height: 12),
                LinearProgressIndicator(
                  value: _total > 0 ? _done / _total : null,
                ),
                const SizedBox(height: 6),
                Text(
                  '正在下载参考图：$_done / $_total',
                  style: theme.textTheme.labelSmall,
                ),
              ],
              if (_failures.isNotEmpty) ...[
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.errorContainer.withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '失败明细（已保留在上方输入框）：',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.error,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      for (final f in _failures.take(5))
                        Padding(
                          padding: const EdgeInsets.only(top: 3),
                          child: Text(
                            '• ${f.url}\n  ${f.reason}',
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              color: theme.colorScheme.error,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _loading ? null : () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton.icon(
          onPressed: _loading ? null : _submit,
          icon: const Icon(Icons.download_rounded, size: 16),
          label: Text(_loading ? '下载中...' : '添加'),
        ),
      ],
    );
  }
}
