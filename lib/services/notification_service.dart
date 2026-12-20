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
  final Set<int> _postedIds = <int>{};
  bool _initialized = false;
  bool isAppInForeground = true;
  String? _launchTaskId;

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

      final launchDetails = await _plugin.getNotificationAppLaunchDetails();
      if (launchDetails != null && launchDetails.didNotificationLaunchApp) {
        final payload = launchDetails.notificationResponse?.payload;
        if (payload != null && payload.isNotEmpty) {
          _launchTaskId = payload;
        }
      }

      _initialized = true;
    } catch (_) {
      // 在无平台插件环境（如单元测试或受限桌面环境）中静默降级
    }
  }

  /// 获取并消费冷启动点击通知带入的 taskId
  String? consumeLaunchTaskId() {
    final id = _launchTaskId;
    _launchTaskId = null;
    return id;
  }

  /// 进入或切回 APP 时自动清理通知栏里的生成完成/失败通知（不影响正在运行的后台保活服务）
  Future<void> clearDeliveredNotifications() async {
    if (kIsWeb) return;
    await init();
    if (!_initialized) {
      _postedIds.clear();
      return;
    }

    try {
      for (final id in List<int>.from(_postedIds)) {
        await _plugin.cancel(id: id);
      }
      _postedIds.clear();

      if (Platform.isAndroid) {
        final active = await _plugin.getActiveNotifications();
        for (final n in active) {
          if (n.id == null) continue;
          if (n.channelId == _doneChannelId || n.channelId == _errorChannelId) {
            await _plugin.cancel(id: n.id!, tag: n.tag);
          }
        }
      } else {
        await _plugin.cancelAll();
      }
    } catch (_) {
      // 忽略无平台通道环境下的清理异常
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

  /// 仅当通知未关闭且用户不在 APP 前台时才展示通知
  bool shouldNotify(NotificationPolicy policy) {
    if (policy == NotificationPolicy.off) return false;
    return !isAppInForeground;
  }

  int _notificationIdFor(String taskId) {
    final raw = taskId.hashCode & 0x7fffffff;
    // 避开后台保活前台服务固定使用的 7901
    return raw == 7901 ? 7902 : raw;
  }

  Future<void> showGenerationSuccess({
    required String taskId,
    required String prompt,
    required int imageCount,
    required NotificationPolicy policy,
    String? previewImageFilePath,
    int? elapsedMs,
  }) async {
    if (!shouldNotify(policy)) return;
    await init();
    if (!_initialized || !shouldNotify(policy)) return;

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
        autoCancel: true,
        styleInformation: style,
        category: AndroidNotificationCategory.status,
      ),
      iOS: const DarwinNotificationDetails(presentAlert: true, presentSound: true),
    );

    if (!shouldNotify(policy)) return;
    final id = _notificationIdFor(taskId);
    _postedIds.add(id);
    await _plugin.show(
      id: id,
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
    if (!shouldNotify(policy)) return;
    await init();
    if (!_initialized || !shouldNotify(policy)) return;

    final cleanErr = errorMessage.replaceAll('\n', ' ');
    final shortErr = cleanErr.length > 80 ? '${cleanErr.substring(0, 80)}…' : cleanErr;

    final details = NotificationDetails(
      android: AndroidNotificationDetails(
        _errorChannelId,
        '图像生成失败通知',
        channelDescription: 'AI 绘图任务出错时推送提醒',
        importance: Importance.defaultImportance,
        priority: Priority.defaultPriority,
        autoCancel: true,
        styleInformation: BigTextStyleInformation(shortErr),
      ),
      iOS: const DarwinNotificationDetails(presentAlert: true, presentSound: true),
    );

    if (!shouldNotify(policy)) return;
    final id = _notificationIdFor(taskId);
    _postedIds.add(id);
    await _plugin.show(
      id: id,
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
