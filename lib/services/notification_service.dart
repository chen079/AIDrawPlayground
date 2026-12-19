import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:permission_handler/permission_handler.dart';

import '../models/app_settings.dart';

/// 本地通知服务：图像生成完毕/失败时推送 Android 富媒体通知（支持 BigPictureStyle 大图预览与点击直达任务详情）
class NotificationService {
  static const String _doneChannelId = 'ai_draw_generation_done';
  static const String _errorChannelId = 'ai_draw_generation_error';

  final FlutterLocalNotificationsPlugin _plugin = FlutterLocalNotificationsPlugin();
  final StreamController<String> _tappedTaskController = StreamController<String>.broadcast();
  bool _initialized = false;
  bool isAppInForeground = true;

  Stream<String> get onNotificationTaskTapped => _tappedTaskController.stream;

  Future<void> init() async {
    if (_initialized || kIsWeb) return;

    const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
    const darwinInit = DarwinInitializationSettings(
      requestAlertPermission: true,
      requestBadgePermission: true,
      requestSoundPermission: true,
    );
    const windowsInit = WindowsInitializationSettings(
      appName: 'AI Draw Playground',
      appUserModelId: 'com.chen079.ai_draw_playground',
      guid: 'b9d9f6f8-3c1a-4b92-8c7b-58f0e95f8901',
    );

    const initSettings = InitializationSettings(
      android: androidInit,
      iOS: darwinInit,
      macOS: darwinInit,
      windows: windowsInit,
    );

    try {
      await _plugin.initialize(
        settings: initSettings,
        onDidReceiveNotificationResponse: (NotificationResponse resp) {
          final payload = resp.payload;
          if (payload != null && payload.isNotEmpty) {
            _tappedTaskController.add(payload);
          }
        },
      );

      if (Platform.isAndroid) {
        final androidImpl = _plugin.resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>();
        await androidImpl?.createNotificationChannel(
          const AndroidNotificationChannel(
            _doneChannelId,
            '图像生成完成通知',
            description: 'AI 绘图任务成功完成时推送通知与结果预览',
            importance: Importance.high,
          ),
        );
        await androidImpl?.createNotificationChannel(
          const AndroidNotificationChannel(
            _errorChannelId,
            '图像生成失败通知',
            description: 'AI 绘图任务出错时推送提醒',
            importance: Importance.defaultImportance,
          ),
        );
      }

      _initialized = true;
    } catch (_) {
      // 在无平台插件环境（如单元测试或受限桌面环境）中静默降级
    }
  }

  Future<bool> requestPermission() async {
    if (kIsWeb) return false;
    if (Platform.isAndroid) {
      final status = await Permission.notification.request();
      return status.isGranted;
    }
    return true;
  }

  Future<bool> isPermissionGranted() async {
    if (kIsWeb) return false;
    if (Platform.isAndroid) {
      return await Permission.notification.isGranted;
    }
    return true;
  }

  bool _shouldNotify(NotificationPolicy policy) {
    switch (policy) {
      case NotificationPolicy.off:
        return false;
      case NotificationPolicy.backgroundOnly:
        return !isAppInForeground;
      case NotificationPolicy.always:
        return true;
    }
  }

  Future<void> showGenerationSuccess({
    required String taskId,
    required String prompt,
    required int imageCount,
    required NotificationPolicy policy,
    String? previewImageFilePath,
    int? elapsedMs,
  }) async {
    if (!_shouldNotify(policy)) return;
    await init();

    final cleanPrompt = prompt.trim().replaceAll('\n', ' ');
    final shortPrompt =
        cleanPrompt.length > 50 ? '${cleanPrompt.substring(0, 50)}…' : cleanPrompt;
    final elapsedText = elapsedMs != null
        ? ' · ${(elapsedMs / 1000).toStringAsFixed(1)}s'
        : '';
    final title = imageCount > 1
        ? '绘图完成 · 已生成 $imageCount 张图片$elapsedText'
        : '绘图完成$elapsedText';

    StyleInformation? style;
    if (Platform.isAndroid &&
        previewImageFilePath != null &&
        !previewImageFilePath.toLowerCase().endsWith('.svg') &&
        await File(previewImageFilePath).exists()) {
      style = BigPictureStyleInformation(
        FilePathAndroidBitmap(previewImageFilePath),
        largeIcon: FilePathAndroidBitmap(previewImageFilePath),
        contentTitle: title,
        summaryText: shortPrompt,
      );
    } else {
      style = BigTextStyleInformation(shortPrompt, contentTitle: title);
    }

    final details = NotificationDetails(
      android: AndroidNotificationDetails(
        _doneChannelId,
        '图像生成完成通知',
        channelDescription: 'AI 绘图任务成功完成时推送通知与结果预览',
        importance: Importance.high,
        priority: Priority.high,
        styleInformation: style,
        category: AndroidNotificationCategory.status,
      ),
      iOS: const DarwinNotificationDetails(presentAlert: true, presentSound: true),
    );

    await _plugin.show(
      id: taskId.hashCode & 0x7fffffff,
      title: title,
      body: shortPrompt,
      notificationDetails: details,
      payload: taskId,
    );
  }

  Future<void> showGenerationFailure({
    required String taskId,
    required String prompt,
    required String errorMessage,
    required NotificationPolicy policy,
  }) async {
    if (!_shouldNotify(policy)) return;
    await init();

    final cleanErr = errorMessage.replaceAll('\n', ' ');
    final shortErr = cleanErr.length > 80 ? '${cleanErr.substring(0, 80)}…' : cleanErr;

    final details = NotificationDetails(
      android: AndroidNotificationDetails(
        _errorChannelId,
        '图像生成失败通知',
        channelDescription: 'AI 绘图任务出错时推送提醒',
        importance: Importance.defaultImportance,
        priority: Priority.defaultPriority,
        styleInformation: BigTextStyleInformation(shortErr),
      ),
      iOS: const DarwinNotificationDetails(presentAlert: true, presentSound: true),
    );

    await _plugin.show(
      id: taskId.hashCode & 0x7fffffff,
      title: '绘图失败',
      body: shortErr,
      notificationDetails: details,
      payload: taskId,
    );
  }

  void dispose() {
    _tappedTaskController.close();
  }
}
