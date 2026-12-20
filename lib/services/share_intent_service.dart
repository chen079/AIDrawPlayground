import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';

import '../domain/image_utils.dart';
import '../models/task_models.dart';

/// 单条来自分享菜单或整册导入的图片元数据（附带相册名称以便自动按相册分库）
class SharedImageItem {
  final String path;
  final String albumName;
  final String displayName;

  const SharedImageItem({
    required this.path,
    this.albumName = '',
    this.displayName = '',
  });
}

/// 接收来自 Android 系统分享菜单（相册单选/多选/多相册分享）的图片
class ShareIntentService {
  static const MethodChannel _channel =
      MethodChannel('com.chen079.ai_draw_playground/share_intent');
  static const _uuid = Uuid();

  final StreamController<List<SharedImageItem>> _controller =
      StreamController<List<SharedImageItem>>.broadcast();
  bool _initialized = false;

  bool get isSupported => !kIsWeb && Platform.isAndroid;

  Stream<List<SharedImageItem>> get onSharedImages => _controller.stream;

  Future<List<SharedImageItem>> initAndConsumeInitial() async {
    if (!isSupported) return const [];
    if (!_initialized) {
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'onSharedImages') {
          final items = _parseItems(call.arguments);
          if (items.isNotEmpty) {
            _controller.add(items);
          }
        }
      });
      _initialized = true;
    }
    try {
      final raw = await _channel.invokeMethod<dynamic>('getInitialSharedImages');
      return _parseItems(raw);
    } catch (_) {
      return const [];
    }
  }

  static List<SharedImageItem> _parseItems(dynamic raw) {
    if (raw is! List) return const [];
    final out = <SharedImageItem>[];
    for (final entry in raw) {
      if (entry is String && entry.trim().isNotEmpty) {
        out.add(SharedImageItem(path: entry.trim()));
      } else if (entry is Map) {
        final path = '${entry['path'] ?? ''}'.trim();
        if (path.isEmpty) continue;
        out.add(
          SharedImageItem(
            path: path,
            albumName: '${entry['albumName'] ?? ''}'.trim(),
            displayName: '${entry['displayName'] ?? ''}'.trim(),
          ),
        );
      }
    }
    return out;
  }

  /// 兼容按路径列表加载分享图片草稿
  Future<List<InputImageDraft>> loadDraftsFromPaths(List<String> paths) {
    return loadDraftsFromItems(
      paths.map((p) => SharedImageItem(path: p)).toList(),
    );
  }

  /// 读取临时分享文件为 InputImageDraft，并在读取后清理缓存临时文件
  Future<List<InputImageDraft>> loadDraftsFromItems(
    List<SharedImageItem> items,
  ) async {
    final drafts = <InputImageDraft>[];
    for (final item in items) {
      final file = File(item.path);
      if (!await file.exists()) continue;
      try {
        final bytes = await file.readAsBytes();
        if (bytes.isEmpty) continue;
        drafts.add(
          InputImageDraft(
            id: _uuid.v4(),
            bytes: bytes,
            mimeType: ImageUtils.detectMimeFromBytes(bytes),
          ),
        );
      } catch (_) {
      } finally {
        try {
          if (await file.exists()) await file.delete();
        } catch (_) {}
      }
    }
    return drafts;
  }

  /// 清理已读取完毕的分享缓存临时文件
  Future<void> cleanupTempFiles(List<SharedImageItem> items) async {
    for (final item in items) {
      try {
        final f = File(item.path);
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
  }

  void dispose() {
    _controller.close();
  }
}
