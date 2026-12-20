import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'notification_service.dart';

/// 后台前台服务入口回调（供 flutter_foreground_task 独立 Isolate 保活使用）
@pragma('vm:entry-point')
void startKeepAliveTaskCallback() {
  FlutterForegroundTask.setTaskHandler(_KeepAliveTaskHandler());
}

class _KeepAliveTaskHandler extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {}

  @override
  void onRepeatEvent(DateTime timestamp) {
    // 心跳事件保持前台服务与主 Isolate 活跃
    FlutterForegroundTask.sendDataToMain({'heartbeat': timestamp.millisecondsSinceEpoch});
  }

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {}
}

class KeepAliveDiagnostics {
  final bool isAndroid;
  final bool isServiceRunning;
  final bool isIgnoringBatteryOptimizations;
  final bool isNotificationPermissionGranted;
  final bool isNetworkLockHeld;

  const KeepAliveDiagnostics({
    required this.isAndroid,
    required this.isServiceRunning,
    required this.isIgnoringBatteryOptimizations,
    required this.isNotificationPermissionGranted,
    required this.isNetworkLockHeld,
  });
}

/// Android 原生后台保活服务：
/// 1. 在 APP 前台时仅持有 WakeLock/WiFi Lock，不展示常驻通知，保持通知栏清爽；
/// 2. 有任务进行且用户离开 APP 进入后台时，自动拉起 ForegroundService (`dataSync`)，
///    仅用单条通知汇总显示「X 个任务正在进行，Y 个任务已完成」并在顶部状态栏可见；
/// 3. 返回 APP 或全部任务完成后立即停止前台服务并清理通知。
class BackgroundKeepAliveService {
  static const MethodChannel _lockChannel =
      MethodChannel('com.chen079.ai_draw_playground/network_lock');

  bool _initialized = false;
  bool _isAppInForeground = true;
  int _activeTaskCount = 0;
  int _completedCount = 0;
  int _failedCount = 0;
  String? _latestPromptPreview;
  DateTime? _firstTaskStartedAt;
  Timer? _elapsedTicker;

  bool get isSupported => !kIsWeb && Platform.isAndroid;
  bool get isAppInForeground => _isAppInForeground;

  Future<void> init() async {
    if (!isSupported || _initialized) return;
    FlutterForegroundTask.initCommunicationPort();
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'ai_draw_keepalive_status_v3',
        channelName: '绘图后台进度通知',
        channelDescription: '切到后台时在顶部通知栏汇总显示进行中与已完成的绘图任务数量',
        onlyAlertOnce: true,
        showWhen: false,
        channelImportance: NotificationChannelImportance.LOW,
        priority: NotificationPriority.LOW,
      ),
      iosNotificationOptions: const IOSNotificationOptions(
        showNotification: false,
        playSound: false,
      ),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.repeat(15000),
        autoRunOnBoot: false,
        autoRunOnMyPackageReplaced: false,
        allowWakeLock: true,
        allowWifiLock: true,
      ),
    );
    _initialized = true;
  }

  /// 格式化当前运行耗时（MM:SS）
  String? currentElapsedLabel() {
    if (_firstTaskStartedAt == null) return null;
    final elapsed = DateTime.now().difference(_firstTaskStartedAt!);
    final mm = elapsed.inMinutes.toString().padLeft(2, '0');
    final ss = (elapsed.inSeconds % 60).toString().padLeft(2, '0');
    return '$mm:$ss';
  }

  /// 同步当前任务状态与前后台状态。
  /// 返回 `true` 表示 Android 前台保活服务当前正在接管并展示单条顶部进度通知。
  Future<bool> syncState({
    required int runningCount,
    required int completedCount,
    required int failedCount,
    required bool isAppInForeground,
    required bool keepAliveEnabled,
    required bool keepScreenAwake,
    String? latestPromptPreview,
  }) async {
    _activeTaskCount = runningCount;
    _completedCount = completedCount;
    _failedCount = failedCount;
    _isAppInForeground = isAppInForeground;
    if (latestPromptPreview != null && latestPromptPreview.trim().isNotEmpty) {
      _latestPromptPreview = latestPromptPreview;
    }

    if (runningCount <= 0) {
      _firstTaskStartedAt = null;
      _latestPromptPreview = null;
      _stopTicker();
      await _releaseNativeLocks();
      if (keepScreenAwake) {
        try {
          await WakelockPlus.disable();
        } catch (_) {}
      }
      await _stopForegroundServiceIfRunning();
      return false;
    }

    _firstTaskStartedAt ??= DateTime.now();

    // 无论前后台，只要有任务进行就持有原生 WakeLock/WiFi Lock 防止网络中断
    await _acquireNativeLocks();

    if (keepScreenAwake && isAppInForeground) {
      try {
        await WakelockPlus.enable();
      } catch (_) {}
    } else if (keepScreenAwake && !isAppInForeground) {
      try {
        await WakelockPlus.disable();
      } catch (_) {}
    }

    // 用户在 APP 内时，不展示前台服务通知，立即停止前台服务通知占用
    if (isAppInForeground || !isSupported || !keepAliveEnabled) {
      _stopTicker();
      await _stopForegroundServiceIfRunning();
      return false;
    }

    // 用户离开 APP 进入后台且有任务运行：拉起/更新唯一一条顶部进度通知
    await init();
    final title = NotificationService.buildSummaryTitle(
      runningCount: _activeTaskCount,
      completedCount: _completedCount,
      failedCount: _failedCount,
    );
    final text = NotificationService.buildSummaryBody(
      runningCount: _activeTaskCount,
      latestPrompt: _latestPromptPreview,
      elapsedText: currentElapsedLabel(),
    );

    try {
      if (await FlutterForegroundTask.isRunningService) {
        await FlutterForegroundTask.updateService(
          notificationTitle: title,
          notificationText: text,
        );
      } else {
        await FlutterForegroundTask.startService(
          serviceId: 7901,
          serviceTypes: [ForegroundServiceTypes.dataSync],
          notificationTitle: title,
          notificationText: text,
          callback: startKeepAliveTaskCallback,
        );
      }
    } catch (_) {
      // 极端 ROM 若拒绝后台拉起 ForegroundService，返回 false 让 NotificationService 降级接管单条进度通知
      _stopTicker();
      return false;
    }

    _elapsedTicker ??= Timer.periodic(const Duration(seconds: 5), (_) async {
      if (_activeTaskCount <= 0 || _isAppInForeground) {
        _stopTicker();
        return;
      }
      if (isSupported && await FlutterForegroundTask.isRunningService) {
        await FlutterForegroundTask.updateService(
          notificationTitle: NotificationService.buildSummaryTitle(
            runningCount: _activeTaskCount,
            completedCount: _completedCount,
            failedCount: _failedCount,
          ),
          notificationText: NotificationService.buildSummaryBody(
            runningCount: _activeTaskCount,
            latestPrompt: _latestPromptPreview,
            elapsedText: currentElapsedLabel(),
          ),
        );
      }
    });
    return true;
  }

  void _stopTicker() {
    _elapsedTicker?.cancel();
    _elapsedTicker = null;
  }

  Future<void> _stopForegroundServiceIfRunning() async {
    if (!isSupported) return;
    try {
      if (await FlutterForegroundTask.isRunningService) {
        await FlutterForegroundTask.stopService();
      }
    } catch (_) {}
  }

  Future<void> _acquireNativeLocks() async {
    if (!isSupported) return;
    try {
      await _lockChannel.invokeMethod('acquire', {'timeoutMs': 1200000});
    } catch (_) {}
  }

  Future<void> _releaseNativeLocks() async {
    if (!isSupported) return;
    try {
      await _lockChannel.invokeMethod('release');
    } catch (_) {}
  }

  Future<bool> requestIgnoreBatteryOptimization() async {
    if (!isSupported) return true;
    try {
      if (await FlutterForegroundTask.isIgnoringBatteryOptimizations) {
        return true;
      }
      return await FlutterForegroundTask.requestIgnoreBatteryOptimization();
    } catch (_) {
      return false;
    }
  }

  Future<KeepAliveDiagnostics> inspectDiagnostics() async {
    if (!isSupported) {
      return const KeepAliveDiagnostics(
        isAndroid: false,
        isServiceRunning: false,
        isIgnoringBatteryOptimizations: true,
        isNotificationPermissionGranted: true,
        isNetworkLockHeld: false,
      );
    }
    final running = await FlutterForegroundTask.isRunningService;
    final ignoringBattery = await FlutterForegroundTask.isIgnoringBatteryOptimizations;
    final notifPerm = await FlutterForegroundTask.checkNotificationPermission();
    bool lockHeld = false;
    try {
      lockHeld = (await _lockChannel.invokeMethod<bool>('isHeld')) ?? false;
    } catch (_) {}
    return KeepAliveDiagnostics(
      isAndroid: true,
      isServiceRunning: running,
      isIgnoringBatteryOptimizations: ignoringBattery,
      isNotificationPermissionGranted: notifPerm == NotificationPermission.granted,
      isNetworkLockHeld: lockHeld,
    );
  }
}
