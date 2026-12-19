package com.chen079.ai_draw_playground

import android.content.Context
import android.net.wifi.WifiManager
import android.os.Build
import android.os.PowerManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * 原生 Android 桥接：在 AI 绘图任务运行期间持有 Partial WakeLock 与 WiFi Lock，
 * 配合 ForegroundService 防止系统 Doze/息屏导致长连接与 SSE 流式绘图断联。
 */
class MainActivity : FlutterActivity() {
    private val channelName = "com.chen079.ai_draw_playground/network_lock"
    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "acquire" -> {
                        val timeoutMs = (call.argument<Number>("timeoutMs")?.toLong() ?: 900_000L)
                            .coerceIn(60_000L, 3_600_000L)
                        acquireLocks(timeoutMs)
                        result.success(true)
                    }
                    "release" -> {
                        releaseLocks()
                        result.success(true)
                    }
                    "isHeld" -> {
                        result.success(wakeLock?.isHeld == true)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun acquireLocks(timeoutMs: Long) {
        val powerManager = getSystemService(Context.POWER_SERVICE) as PowerManager
        if (wakeLock == null) {
            wakeLock = powerManager.newWakeLock(
                PowerManager.PARTIAL_WAKE_LOCK,
                "AIDrawPlayground::GenerationWakeLock"
            ).apply {
                setReferenceCounted(false)
            }
        }
        if (wakeLock?.isHeld != true) {
            wakeLock?.acquire(timeoutMs)
        }

        val wifiManager = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
        if (wifiLock == null) {
            val mode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                WifiManager.WIFI_MODE_FULL_LOW_LATENCY
            } else {
                @Suppress("DEPRECATION")
                WifiManager.WIFI_MODE_FULL_HIGH_PERF
            }
            wifiLock = wifiManager.createWifiLock(mode, "AIDrawPlayground::GenerationWifiLock").apply {
                setReferenceCounted(false)
            }
        }
        if (wifiLock?.isHeld != true) {
            wifiLock?.acquire()
        }
    }

    private fun releaseLocks() {
        try {
            if (wakeLock?.isHeld == true) {
                wakeLock?.release()
            }
        } catch (_: Throwable) {
        }
        try {
            if (wifiLock?.isHeld == true) {
                wifiLock?.release()
            }
        } catch (_: Throwable) {
        }
    }

    override fun onDestroy() {
        releaseLocks()
        super.onDestroy()
    }
}
