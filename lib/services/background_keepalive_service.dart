import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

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
/// 1. 绘图任务开始时自动拉起 Android ForegroundService (`dataSync`)，系统不会在切后台/锁屏时冻结进程；
/// 2. 通过原生 MethodChannel 持有 `PARTIAL_WAKE_LOCK` + `WIFI_MODE_FULL_LOW_LATENCY`，防止息屏断网/SSE 断开；
/// 3. 所有任务完成后自动停止前台服务并释放锁，零待机耗电。
class BackgroundKeepAliveService {
  static const MethodChannel _lockChannel =
      MethodChannel('com.chen079.ai_draw_playground/network_lock');

  bool _initialized = false;
  int _activeTaskCount = 0;
  DateTime? _firstTaskStartedAt;
  Timer? _elapsedTicker;

  bool get isSupported => !kIsWeb && Platform.isAndroid;

  Future<void> init() async {
    if (!isSupported || _initialized) return;
    FlutterForegroundTask.initCommunicationPort();
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'ai_draw_keepalive_silent_v2',
        channelName: '绘图后台保活服务',
        channelDescription: '在 AI 绘图生成期间保持网络连接，静默不占状态栏图标',
        onlyAlertOnce: true,
        showWhen: false,
        channelImportance: NotificationChannelImportance.MIN,
        priority: NotificationPriority.MIN,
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

  /// 更新当前正在运行的绘图/Agent 任务数，自动启停前台服务与原生网络锁
  Future<void> updateActiveTasks({
    required int runningCount,
    required bool keepAliveEnabled,
    required bool keepScreenAwake,
    String? latestPromptPreview,
  }) async {
    _activeTaskCount = runningCount;

    if (runningCount <= 0) {
      _firstTaskStartedAt = null;
      _elapsedTicker?.cancel();
      _elapsedTicker = null;
      await _releaseNativeLocks();
      if (keepScreenAwake) {
        try {
          await WakelockPlus.disable();
        } catch (_) {}
      }
      if (isSupported && await FlutterForegroundTask.isRunningService) {
        await FlutterForegroundTask.stopService();
      }
      return;
    }

    _firstTaskStartedAt ??= DateTime.now();

    if (keepScreenAwake) {
      try {
        await WakelockPlus.enable();
      } catch (_) {}
    }

    if (!isSupported || !keepAliveEnabled) return;

    await init();
    await _acquireNativeLocks();

    final title = 'AI Draw Playground · 正在绘图 ($runningCount)';
    final text = _buildNotificationText(latestPromptPreview);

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

    _elapsedTicker ??= Timer.periodic(const Duration(seconds: 5), (_) async {
      if (_activeTaskCount <= 0) {
        _elapsedTicker?.cancel();
        _elapsedTicker = null;
        return;
      }
      if (isSupported && await FlutterForegroundTask.isRunningService) {
        await FlutterForegroundTask.updateService(
          notificationTitle: 'AI Draw Playground · 正在绘图 ($_activeTaskCount)',
          notificationText: _buildNotificationText(null),
        );
      }
    });
  }

  String _buildNotificationText(String? promptPreview) {
    final elapsed = _firstTaskStartedAt == null
        ? Duration.zero
        : DateTime.now().difference(_firstTaskStartedAt!);
    final mm = elapsed.inMinutes.toString().padLeft(2, '0');
    final ss = (elapsed.inSeconds % 60).toString().padLeft(2, '0');
    if (promptPreview != null && promptPreview.trim().isNotEmpty) {
      final clean = promptPreview.trim().replaceAll('\n', ' ');
      final short = clean.length > 26 ? '${clean.substring(0, 26)}…' : clean;
      return '后台保活连接中 ($mm:$ss) · $short';
    }
    return '后台保活连接中，切出应用不会断联 ($mm:$ss)';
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
