package com.chen079.ai_draw_playground

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream

/**
 * 原生 Android 桥接：
 * 1. 在 AI 绘图任务运行期间持有 Partial WakeLock 与 WiFi Lock，配合 ForegroundService 防止切后台/息屏断联；
 * 2. 接收系统相册等应用通过 ACTION_SEND / ACTION_SEND_MULTIPLE 分享的单张或多张图片，直接导入为参考图。
 */
class MainActivity : FlutterActivity() {
    private val lockChannelName = "com.chen079.ai_draw_playground/network_lock"
    private val shareChannelName = "com.chen079.ai_draw_playground/share_intent"
    private val clipboardChannelName = "com.chen079.ai_draw_playground/clipboard"

    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null
    private var shareChannel: MethodChannel? = null
    private val pendingSharedPaths = mutableListOf<String>()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        handleIncomingShareIntent(intent, pushLive = false)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIncomingShareIntent(intent, pushLive = true)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, lockChannelName)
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

        shareChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, shareChannelName).apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "getInitialSharedImages" -> {
                        val copy = pendingSharedPaths.toList()
                        pendingSharedPaths.clear()
                        result.success(copy)
                    }
                    else -> result.notImplemented()
                }
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, clipboardChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "copyImage" -> {
                        val path = call.argument<String>("path")
                        if (path.isNullOrBlank()) {
                            result.success(false)
                            return@setMethodCallHandler
                        }
                        result.success(copyImageFileToClipboard(path))
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun copyImageFileToClipboard(sourcePath: String): Boolean {
        return try {
            val src = File(sourcePath)
            if (!src.exists() || !src.isFile) return false
            val dir = File(cacheDir, "clipboard_images").apply {
                if (!exists()) mkdirs()
            }
            val ext = src.extension.ifBlank { "png" }
            val dest = File(dir, "clip_${System.currentTimeMillis()}.$ext")
            src.copyTo(dest, overwrite = true)
            val uri = FileProvider.getUriForFile(
                this,
                "${applicationContext.packageName}.clipboard_provider",
                dest
            )
            val clipboard = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            clipboard.setPrimaryClip(ClipData.newUri(contentResolver, "Image", uri))
            true
        } catch (_: Throwable) {
            false
        }
    }

    private fun handleIncomingShareIntent(intent: Intent?, pushLive: Boolean) {
        if (intent == null) return
        val action = intent.action ?: return
        if (action != Intent.ACTION_SEND && action != Intent.ACTION_SEND_MULTIPLE) return

        val uris = LinkedHashSet<Uri>()

        if (action == Intent.ACTION_SEND) {
            val streamUri = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
            } else {
                @Suppress("DEPRECATION")
                intent.getParcelableExtra(Intent.EXTRA_STREAM)
            }
            if (streamUri != null) uris.add(streamUri)
        } else {
            val streamUris = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
            } else {
                @Suppress("DEPRECATION")
                intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM)
            }
            if (streamUris != null) uris.addAll(streamUris)
        }

        // 兼容部分国产 ROM 相册把多选图片 URI 放在 clipData 中
        val clip = intent.clipData
        if (clip != null) {
            for (i in 0 until clip.itemCount) {
                clip.getItemAt(i)?.uri?.let { uris.add(it) }
            }
        }

        if (uris.isEmpty()) return

        val stagedPaths = copyUrisToCache(uris.toList())
        if (stagedPaths.isEmpty()) return

        if (pushLive && shareChannel != null) {
            shareChannel?.invokeMethod("onSharedImages", stagedPaths)
        } else {
            pendingSharedPaths.addAll(stagedPaths)
        }
    }

    private fun copyUrisToCache(uris: List<Uri>): List<String> {
        val dir = File(cacheDir, "shared_imports").apply {
            if (!exists()) mkdirs()
        }
        val outPaths = mutableListOf<String>()
        val ts = System.currentTimeMillis()

        uris.forEachIndexed { idx, uri ->
            try {
                val mime = contentResolver.getType(uri)
                if (mime != null && !mime.startsWith("image/")) return@forEachIndexed
                val ext = MimeTypeMap.getSingleton()
                    .getExtensionFromMimeType(mime)
                    ?.takeIf { it.isNotBlank() }
                    ?: "png"
                val dest = File(dir, "share_${ts}_$idx.$ext")
                contentResolver.openInputStream(uri)?.use { input ->
                    FileOutputStream(dest).use { output ->
                        input.copyTo(output)
                    }
                }
                if (dest.exists() && dest.length() > 0L) {
                    outPaths.add(dest.absolutePath)
                }
            } catch (_: Throwable) {
                // 跳过单张不可读的图片，继续处理其余图片
            }
        }
        return outPaths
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
