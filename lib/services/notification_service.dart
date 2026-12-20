import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:permission_handler/permission_handler.dart';

import '../models/app_settings.dart';

/// 本地通知服务（单条聚合模式）：
/// 1. 用户在 APP 内时不显示通知，进入/切回 APP 自动清理通知栏；
/// 2. 切到后台时始终仅使用固定单一通知 ID 汇总展示「X 个任务正在进行，Y 个任务已完成」等状态，不堆叠多条通知。
class NotificationService {
  static const String _progressChannelId = 'ai_draw_generation_progress';
  static const String _doneChannelId = 'ai_draw_generation_done';
  static const String _errorChannelId = 'ai_draw_generation_error';

  /// 全局唯一聚合通知 ID（避开后台保活前台服务使用的 7901）
  static const int summaryNotificationId = 7902;

  final FlutterLocalNotificationsPlugin _plugin = FlutterLocalNotificationsPlugin();
  final StreamController<String> _tappedTaskController = StreamController<String>.broadcast();
  bool _initialized = false;
  bool isAppInForeground = true;
  String? _launchTaskId;

  Stream<String> get onNotificationTaskTapped => _tappedTaskController.stream;

  /// 构建单条聚合通知标题，如：
  /// - `2 个任务正在进行`
  /// - `2 个任务正在进行，1 个任务已完成`
  /// - `3 个任务已完成`
  /// - `2 个任务已完成，1 个失败`
  static String buildSummaryTitle({
    required int runningCount,
    required int completedCount,
    required int failedCount,
  }) {
    final parts = <String>[];
    if (runningCount > 0) {
      parts.add('$runningCount 个任务正在进行');
    }
    if (completedCount > 0) {
      parts.add('$completedCount 个任务已完成');
    }
    if (failedCount > 0) {
      parts.add(
        runningCount == 0 && completedCount == 0
            ? '$failedCount 个任务生成失败'
            : '$failedCount 个失败',
      );
    }
    return parts.join('，');
  }

  /// 构建简洁提示正文
  static String buildSummaryBody({
    required int runningCount,
    String? latestPrompt,
    String? latestError,
    String? elapsedText,
  }) {
    final cleanPrompt = latestPrompt?.trim().replaceAll('\n', ' ') ?? '';
    final shortPrompt = cleanPrompt.length > 48
        ? '${cleanPrompt.substring(0, 48)}…'
        : cleanPrompt;

    if (runningCount > 0) {
      final timer = (elapsedText != null && elapsedText.isNotEmpty) ? ' ($elapsedText)' : '';
      if (shortPrompt.isNotEmpty) {
        return '后台运行中$timer · $shortPrompt';
      }
      return '后台运行中$timer，切出应用不会断联';
    }

    if (shortPrompt.isNotEmpty) return shortPrompt;
    final cleanErr = latestError?.trim().replaceAll('\n', ' ') ?? '';
    if (cleanErr.isNotEmpty) {
      return cleanErr.length > 72 ? '${cleanErr.substring(0, 72)}…' : cleanErr;
    }
    return '点击返回应用查看生成结果';
  }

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
            _progressChannelId,
            '绘图后台进度通知',
            description: '切到后台时汇总展示正在进行与已完成的绘图任务数量',
            importance: Importance.low,
          ),
        );
        await androidImpl?.createNotificationChannel(
          const AndroidNotificationChannel(
            _doneChannelId,
            '图像生成完成通知',
            description: 'AI 绘图任务在后台完成时以单条汇总通知提醒并预览成图',
            importance: Importance.high,
          ),
        );
        await androidImpl?.createNotificationChannel(
          const AndroidNotificationChannel(
            _errorChannelId,
            '图像生成失败通知',
            description: 'AI 绘图任务在后台失败时以单条汇总通知提醒',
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

  /// 进入或切回 APP 时自动清理通知栏（不影响保活服务自身启停逻辑）
  Future<void> clearDeliveredNotifications() async {
    if (kIsWeb) return;
    await init();
    if (!_initialized) return;

    try {
      await _plugin.cancel(id: summaryNotificationId);

      if (Platform.isAndroid) {
        final active = await _plugin.getActiveNotifications();
        for (final n in active) {
          if (n.id == null) continue;
          if (n.channelId == _doneChannelId ||
              n.channelId == _errorChannelId ||
              n.channelId == _progressChannelId) {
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

  /// 后台仍有任务进行中（且未启用前台保活服务通知时），以单条常驻进度通知展示聚合数量
  Future<void> showBackgroundProgressSummary({
    required int runningCount,
    required int completedCount,
    required int failedCount,
    required NotificationPolicy policy,
    String? latestPrompt,
    String? elapsedText,
  }) async {
    if (!shouldNotify(policy) || runningCount <= 0) return;
    await init();
    if (!_initialized || !shouldNotify(policy)) return;

    final title = buildSummaryTitle(
      runningCount: runningCount,
      completedCount: completedCount,
      failedCount: failedCount,
    );
    final body = buildSummaryBody(
      runningCount: runningCount,
      latestPrompt: latestPrompt,
      elapsedText: elapsedText,
    );

    final details = NotificationDetails(
      android: AndroidNotificationDetails(
        _progressChannelId,
        '绘图后台进度通知',
        channelDescription: '切到后台时汇总展示正在进行与已完成的绘图任务数量',
        importance: Importance.low,
        priority: Priority.low,
        ongoing: true,
        onlyAlertOnce: true,
        autoCancel: false,
        showWhen: false,
        category: AndroidNotificationCategory.progress,
      ),
      iOS: const DarwinNotificationDetails(presentAlert: false, presentSound: false),
      windows: const WindowsNotificationDetails(),
    );

    if (!shouldNotify(policy)) return;
    await _plugin.show(
      id: summaryNotificationId,
      title: title,
      body: body,
      notificationDetails: details,
    );
  }

  /// 后台所有任务结束后，以同一条聚合通知展示完成/失败总数与最新成图预览
  Future<void> showBackgroundCompletedSummary({
    required int completedCount,
    required int failedCount,
    required NotificationPolicy policy,
    String? latestTaskId,
    String? latestPrompt,
    String? latestPreviewImagePath,
    String? latestError,
  }) async {
    if (!shouldNotify(policy) || (completedCount <= 0 && failedCount <= 0)) return;
    await init();
    if (!_initialized || !shouldNotify(policy)) return;

    final title = buildSummaryTitle(
      runningCount: 0,
      completedCount: completedCount,
      failedCount: failedCount,
    );
    final body = buildSummaryBody(
      runningCount: 0,
      latestPrompt: latestPrompt,
      latestError: latestError,
    );

    final isAllFailed = completedCount == 0 && failedCount > 0;
    StyleInformation? style;
    if (!isAllFailed &&
        Platform.isAndroid &&
        latestPreviewImagePath != null &&
        !latestPreviewImagePath.toLowerCase().endsWith('.svg') &&
        await File(latestPreviewImagePath).exists()) {
      style = BigPictureStyleInformation(
        FilePathAndroidBitmap(latestPreviewImagePath),
        largeIcon: FilePathAndroidBitmap(latestPreviewImagePath),
        contentTitle: title,
        summaryText: body,
      );
    } else {
      style = BigTextStyleInformation(body, contentTitle: title);
    }

    final details = NotificationDetails(
      android: AndroidNotificationDetails(
        isAllFailed ? _errorChannelId : _doneChannelId,
        isAllFailed ? '图像生成失败通知' : '图像生成完成通知',
        channelDescription: isAllFailed
            ? 'AI 绘图任务在后台失败时以单条汇总通知提醒'
            : 'AI 绘图任务在后台完成时以单条汇总通知提醒并预览成图',
        importance: isAllFailed ? Importance.defaultImportance : Importance.high,
        priority: isAllFailed ? Priority.defaultPriority : Priority.high,
        autoCancel: true,
        ongoing: false,
        styleInformation: style,
        category: AndroidNotificationCategory.status,
      ),
      iOS: const DarwinNotificationDetails(presentAlert: true, presentSound: true),
      windows: const WindowsNotificationDetails(),
    );

    if (!shouldNotify(policy)) return;
    await _plugin.show(
      id: summaryNotificationId,
      title: title,
      body: body,
      notificationDetails: details,
      payload: latestTaskId,
    );
  }

  void dispose() {
    _tappedTaskController.close();
  }
}
