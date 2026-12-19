import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';

import '../domain/image_utils.dart';
import '../models/task_models.dart';

/// 接收来自 Android 系统分享菜单（相册单选/多选分享）的图片并转换为参考图草稿
class ShareIntentService {
  static const MethodChannel _channel =
      MethodChannel('com.chen079.ai_draw_playground/share_intent');
  static const _uuid = Uuid();

  final StreamController<List<String>> _controller =
      StreamController<List<String>>.broadcast();
  bool _initialized = false;

  bool get isSupported => !kIsWeb && Platform.isAndroid;

  Stream<List<String>> get onSharedImagePaths => _controller.stream;

  Future<List<String>> initAndConsumeInitial() async {
    if (!isSupported) return const [];
    if (!_initialized) {
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'onSharedImages') {
          final paths = _parsePaths(call.arguments);
          if (paths.isNotEmpty) {
            _controller.add(paths);
          }
        }
      });
      _initialized = true;
    }
    try {
      final raw = await _channel.invokeMethod<dynamic>('getInitialSharedImages');
      return _parsePaths(raw);
    } catch (_) {
      return const [];
    }
  }

  static List<String> _parsePaths(dynamic raw) {
    if (raw is! List) return const [];
    return raw
        .whereType<String>()
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
  }

  /// 读取临时分享文件为 InputImageDraft，并在读取后清理缓存临时文件
  Future<List<InputImageDraft>> loadDraftsFromPaths(List<String> paths) async {
    final drafts = <InputImageDraft>[];
    for (final path in paths) {
      final file = File(path);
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

  void dispose() {
    _controller.close();
  }
}
