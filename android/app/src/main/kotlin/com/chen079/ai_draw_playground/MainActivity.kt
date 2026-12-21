package com.chen079.ai_draw_playground

import android.content.ClipData
import android.content.ClipboardManager
import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ImageDecoder
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.util.Size
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.util.concurrent.Executors

/**
 * 原生 Android 桥接：
 * 1. Partial WakeLock + WiFi Lock 配合 ForegroundService 防后台/息屏断联；
 * 2. 接收 ACTION_SEND / ACTION_SEND_MULTIPLE 分享的单张/多张/多相册图片并解析所属相册名称；
 * 3. MediaStore 本机相册浏览与整册导入（支持一次勾选多个相册按相册名自动分库）；
 * 4. FileProvider 图片剪贴板复制。
 */
class MainActivity : FlutterActivity() {
    private val lockChannelName = "com.chen079.ai_draw_playground/network_lock"
    private val shareChannelName = "com.chen079.ai_draw_playground/share_intent"
    private val clipboardChannelName = "com.chen079.ai_draw_playground/clipboard"
    private val albumsChannelName = "com.chen079.ai_draw_playground/gallery_albums"
    private val transcodeChannelName = "com.chen079.ai_draw_playground/image_transcode"

    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null
    private var shareChannel: MethodChannel? = null
    private val pendingSharedItems = mutableListOf<Map<String, String>>()
    private val ioExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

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
                        val copy = pendingSharedItems.toList()
                        pendingSharedItems.clear()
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

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, albumsChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "listAlbums" -> {
                        ioExecutor.execute {
                            try {
                                val albums = queryDeviceAlbums()
                                mainHandler.post { result.success(albums) }
                            } catch (e: Throwable) {
                                mainHandler.post {
                                    result.error("ALBUM_LIST_ERROR", e.message, null)
                                }
                            }
                        }
                    }
                    "readAlbumImages" -> {
                        val bucketIds = call.argument<List<String>>("bucketIds") ?: emptyList()
                        ioExecutor.execute {
                            try {
                                val items = copyAlbumsToCache(bucketIds)
                                mainHandler.post { result.success(items) }
                            } catch (e: Throwable) {
                                mainHandler.post {
                                    result.error("ALBUM_READ_ERROR", e.message, null)
                                }
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, transcodeChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "transcodeToJpeg" -> {
                        val bytes = call.argument<ByteArray>("bytes")
                        val quality = (call.argument<Number>("quality")?.toInt() ?: 94).coerceIn(70, 100)
                        if (bytes == null || bytes.isEmpty()) {
                            result.success(null)
                            return@setMethodCallHandler
                        }
                        ioExecutor.execute {
                            val out = transcodeBytesToJpeg(bytes, quality)
                            mainHandler.post { result.success(out) }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun isStandardWebMime(mime: String?): Boolean {
        val m = mime?.lowercase()?.trim() ?: return false
        return m == "image/jpeg" || m == "image/jpg" || m == "image/png" ||
            m == "image/webp" || m == "image/gif"
    }

    private fun isStandardWebMagic(header: ByteArray, length: Int): Boolean {
        if (length < 4) return false
        // PNG
        if (header[0] == 0x89.toByte() && header[1] == 0x50.toByte() &&
            header[2] == 0x4E.toByte() && header[3] == 0x47.toByte()
        ) return true
        // JPEG
        if (header[0] == 0xFF.toByte() && header[1] == 0xD8.toByte() &&
            header[2] == 0xFF.toByte()
        ) return true
        // GIF
        if (header[0] == 'G'.code.toByte() && header[1] == 'I'.code.toByte() &&
            header[2] == 'F'.code.toByte() && header[3] == '8'.code.toByte()
        ) return true
        // WEBP
        if (length >= 12 &&
            header[0] == 'R'.code.toByte() && header[1] == 'I'.code.toByte() &&
            header[2] == 'F'.code.toByte() && header[3] == 'F'.code.toByte() &&
            header[8] == 'W'.code.toByte() && header[9] == 'E'.code.toByte() &&
            header[10] == 'B'.code.toByte() && header[11] == 'P'.code.toByte()
        ) return true
        return false
    }

    private fun transcodeBytesToJpeg(bytes: ByteArray, quality: Int = 94): ByteArray? {
        return try {
            val bmp: Bitmap? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                val source = ImageDecoder.createSource(ByteBuffer.wrap(bytes))
                ImageDecoder.decodeBitmap(source) { decoder, _, _ ->
                    decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                }
            } else {
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
            }
            if (bmp == null) return null
            val baos = ByteArrayOutputStream()
            bmp.compress(Bitmap.CompressFormat.JPEG, quality, baos)
            bmp.recycle()
            baos.toByteArray()
        } catch (_: Throwable) {
            null
        }
    }

    private fun transcodeUriToJpegFile(uri: Uri, destFile: File, quality: Int = 94): Boolean {
        return try {
            val bmp: Bitmap? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                val source = ImageDecoder.createSource(contentResolver, uri)
                ImageDecoder.decodeBitmap(source) { decoder, _, _ ->
                    decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                }
            } else {
                contentResolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it) }
            }
            if (bmp == null) return false
            FileOutputStream(destFile).use { fos ->
                bmp.compress(Bitmap.CompressFormat.JPEG, quality, fos)
            }
            bmp.recycle()
            destFile.exists() && destFile.length() > 0L
        } catch (_: Throwable) {
            false
        }
    }

    private fun queryDeviceAlbums(): List<Map<String, Any>> {
        val projection = arrayOf(
            MediaStore.Images.Media._ID,
            MediaStore.Images.Media.BUCKET_ID,
            MediaStore.Images.Media.BUCKET_DISPLAY_NAME,
            MediaStore.Images.Media.DATE_MODIFIED
        )
        data class BucketAcc(
            val bucketId: String,
            val name: String,
            var count: Int,
            val firstImageId: Long
        )
        val buckets = LinkedHashMap<String, BucketAcc>()
        val sortOrder = "${MediaStore.Images.Media.DATE_MODIFIED} DESC"

        contentResolver.query(
            MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
            projection,
            null,
            null,
            sortOrder
        )?.use { cursor ->
            val idCol = cursor.getColumnIndexOrThrow(MediaStore.Images.Media._ID)
            val bucketIdCol = cursor.getColumnIndex(MediaStore.Images.Media.BUCKET_ID)
            val bucketNameCol = cursor.getColumnIndex(MediaStore.Images.Media.BUCKET_DISPLAY_NAME)

            while (cursor.moveToNext()) {
                val imgId = cursor.getLong(idCol)
                val bId = if (bucketIdCol >= 0) cursor.getString(bucketIdCol) ?: "default" else "default"
                val bName = if (bucketNameCol >= 0) {
                    cursor.getString(bucketNameCol)?.takeIf { it.isNotBlank() } ?: "未分类相册"
                } else {
                    "未分类相册"
                }
                val existing = buckets[bId]
                if (existing == null) {
                    buckets[bId] = BucketAcc(bId, bName, 1, imgId)
                } else {
                    existing.count += 1
                }
            }
        }

        val thumbDir = File(cacheDir, "album_thumbs").apply { if (!exists()) mkdirs() }
        val resultList = mutableListOf<Map<String, Any>>()
        for (acc in buckets.values) {
            val coverPath = generateAlbumThumbnail(acc.bucketId, acc.firstImageId, thumbDir)
            resultList.add(
                mapOf(
                    "bucketId" to acc.bucketId,
                    "name" to acc.name,
                    "count" to acc.count,
                    "coverPath" to (coverPath ?: "")
                )
            )
        }
        return resultList
    }

    private fun generateAlbumThumbnail(bucketId: String, imageId: Long, thumbDir: File): String? {
        val safeName = bucketId.replace(Regex("[^a-zA-Z0-9_-]"), "_")
        val outFile = File(thumbDir, "thumb_$safeName.jpg")
        return try {
            val uri = ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, imageId)
            val bmp: Bitmap? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                try {
                    contentResolver.loadThumbnail(uri, Size(240, 240), null)
                } catch (_: Throwable) {
                    decodeSampledBitmap(uri, 240)
                }
            } else {
                decodeSampledBitmap(uri, 240)
            }
            if (bmp != null) {
                FileOutputStream(outFile).use { fos ->
                    bmp.compress(Bitmap.CompressFormat.JPEG, 82, fos)
                }
                bmp.recycle()
                outFile.absolutePath
            } else {
                null
            }
        } catch (_: Throwable) {
            null
        }
    }

    private fun decodeSampledBitmap(uri: Uri, targetPx: Int): Bitmap? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        contentResolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, bounds) }
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
        var sample = 1
        while (bounds.outWidth / sample > targetPx * 2 || bounds.outHeight / sample > targetPx * 2) {
            sample *= 2
        }
        val opts = BitmapFactory.Options().apply { inSampleSize = sample }
        return contentResolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, opts) }
    }

    private fun copyAlbumsToCache(bucketIds: List<String>): List<Map<String, String>> {
        if (bucketIds.isEmpty()) return emptyList()
        val dir = File(cacheDir, "album_imports").apply { if (!exists()) mkdirs() }
        val ts = System.currentTimeMillis()
        val out = mutableListOf<Map<String, String>>()
        val placeholders = bucketIds.joinToString(",") { "?" }
        val projection = arrayOf(
            MediaStore.Images.Media._ID,
            MediaStore.Images.Media.BUCKET_DISPLAY_NAME,
            MediaStore.Images.Media.DISPLAY_NAME,
            MediaStore.Images.Media.MIME_TYPE
        )
        var idx = 0
        contentResolver.query(
            MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
            projection,
            "${MediaStore.Images.Media.BUCKET_ID} IN ($placeholders)",
            bucketIds.toTypedArray(),
            "${MediaStore.Images.Media.DATE_MODIFIED} DESC"
        )?.use { cursor ->
            val idCol = cursor.getColumnIndexOrThrow(MediaStore.Images.Media._ID)
            val albumCol = cursor.getColumnIndex(MediaStore.Images.Media.BUCKET_DISPLAY_NAME)
            val nameCol = cursor.getColumnIndex(MediaStore.Images.Media.DISPLAY_NAME)
            val mimeCol = cursor.getColumnIndex(MediaStore.Images.Media.MIME_TYPE)

            while (cursor.moveToNext()) {
                try {
                    val imgId = cursor.getLong(idCol)
                    val uri = ContentUris.withAppendedId(
                        MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                        imgId
                    )
                    val albumName = if (albumCol >= 0) {
                        cursor.getString(albumCol)?.takeIf { it.isNotBlank() } ?: "未分类相册"
                    } else {
                        "未分类相册"
                    }
                    val displayName = if (nameCol >= 0) {
                        cursor.getString(nameCol)?.takeIf { it.isNotBlank() } ?: "image_$idx"
                    } else {
                        "image_$idx"
                    }
                    val mime = if (mimeCol >= 0) cursor.getString(mimeCol) else null
                    val needTranscode = !isStandardWebMime(mime)
                    val ext = if (needTranscode) {
                        "jpg"
                    } else {
                        MimeTypeMap.getSingleton()
                            .getExtensionFromMimeType(mime)
                            ?.takeIf { it.isNotBlank() }
                            ?: "png"
                    }
                    val dest = File(dir, "alb_${ts}_${idx}.$ext")
                    idx++
                    if (needTranscode) {
                        if (!transcodeUriToJpegFile(uri, dest)) {
                            contentResolver.openInputStream(uri)?.use { input ->
                                FileOutputStream(dest).use { output ->
                                    input.copyTo(output)
                                }
                            }
                        }
                    } else {
                        contentResolver.openInputStream(uri)?.use { input ->
                            FileOutputStream(dest).use { output ->
                                input.copyTo(output)
                            }
                        }
                    }
                    if (dest.exists() && dest.length() > 0L) {
                        out.add(
                            mapOf(
                                "path" to dest.absolutePath,
                                "albumName" to albumName,
                                "displayName" to displayName
                            )
                        )
                    }
                } catch (_: Throwable) {
                }
            }
        }
        return out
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

        val stagedItems = copyUrisToCache(uris.toList())
        if (stagedItems.isEmpty()) return

        if (pushLive && shareChannel != null) {
            shareChannel?.invokeMethod("onSharedImages", stagedItems)
        } else {
            pendingSharedItems.addAll(stagedItems)
        }
    }

    private fun resolveUriMeta(uri: Uri, fallbackIndex: Int): Pair<String, String> {
        var albumName = ""
        var displayName = ""

        // 1. 尝试直接从 MediaStore 列查询相册名与文件名
        try {
            val cols = mutableListOf(
                MediaStore.Images.Media.BUCKET_DISPLAY_NAME,
                OpenableColumns.DISPLAY_NAME
            )
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                cols.add(MediaStore.Images.Media.RELATIVE_PATH)
            }
            contentResolver.query(uri, cols.toTypedArray(), null, null, null)?.use { c ->
                if (c.moveToFirst()) {
                    val bIdx = c.getColumnIndex(MediaStore.Images.Media.BUCKET_DISPLAY_NAME)
                    if (bIdx >= 0) {
                        albumName = c.getString(bIdx)?.trim() ?: ""
                    }
                    val nIdx = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (nIdx >= 0) {
                        displayName = c.getString(nIdx)?.trim() ?: ""
                    }
                    if (albumName.isBlank() && Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        val rIdx = c.getColumnIndex(MediaStore.Images.Media.RELATIVE_PATH)
                        if (rIdx >= 0) {
                            val rel = c.getString(rIdx)?.trim()?.trimEnd('/') ?: ""
                            if (rel.isNotEmpty()) {
                                albumName = rel.substringAfterLast('/')
                            }
                        }
                    }
                }
            }
        } catch (_: Throwable) {
        }

        // 2. 如果未查到文件名，尝试用 OpenableColumns 单独查一次
        if (displayName.isBlank()) {
            try {
                contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                    if (c.moveToFirst()) {
                        val idx = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                        if (idx >= 0) displayName = c.getString(idx)?.trim() ?: ""
                    }
                }
            } catch (_: Throwable) {
            }
        }

        // 3. 如果依然未解析出相册名，尝试从 URI 路径父目录段提取（兼容文件管理器 / 部分 ROM 相册 URI）
        if (albumName.isBlank()) {
            try {
                val decoded = Uri.decode(uri.path ?: "")
                val parts = decoded.split('/').filter { it.isNotBlank() }
                if (parts.size >= 2) {
                    val parent = parts[parts.size - 2]
                    val ignored = setOf(
                        "external", "images", "media", "document", "raw",
                        "root", "0", "emulated", "storage", "cache", "files"
                    )
                    if (parent.lowercase() !in ignored && !parent.all { it.isDigit() }) {
                        albumName = parent.substringAfterLast(':')
                    }
                }
            } catch (_: Throwable) {
            }
        }

        if (displayName.isBlank()) {
            displayName = uri.lastPathSegment?.substringAfterLast('/')?.ifBlank { null }
                ?: "image_${fallbackIndex + 1}"
        }
        return Pair(albumName, displayName)
    }

    private fun isValidImageMagic(header: ByteArray, length: Int): Boolean {
        if (length < 4) return false
        // PNG: 89 50 4E 47
        if (header[0] == 0x89.toByte() && header[1] == 0x50.toByte() &&
            header[2] == 0x4E.toByte() && header[3] == 0x47.toByte()
        ) return true
        // JPEG: FF D8 FF
        if (header[0] == 0xFF.toByte() && header[1] == 0xD8.toByte() &&
            header[2] == 0xFF.toByte()
        ) return true
        // GIF: GIF8
        if (header[0] == 'G'.code.toByte() && header[1] == 'I'.code.toByte() &&
            header[2] == 'F'.code.toByte() && header[3] == '8'.code.toByte()
        ) return true
        // BMP: BM
        if (header[0] == 'B'.code.toByte() && header[1] == 'M'.code.toByte()) return true
        // WEBP: RIFF....WEBP
        if (length >= 12 &&
            header[0] == 'R'.code.toByte() && header[1] == 'I'.code.toByte() &&
            header[2] == 'F'.code.toByte() && header[3] == 'F'.code.toByte() &&
            header[8] == 'W'.code.toByte() && header[9] == 'E'.code.toByte() &&
            header[10] == 'B'.code.toByte() && header[11] == 'P'.code.toByte()
        ) return true
        // HEIC / AVIF: ....ftyp
        if (length >= 12 &&
            header[4] == 'f'.code.toByte() && header[5] == 't'.code.toByte() &&
            header[6] == 'y'.code.toByte() && header[7] == 'p'.code.toByte()
        ) return true
        return false
    }

    private fun copyUrisToCache(uris: List<Uri>): List<Map<String, String>> {
        val dir = File(cacheDir, "shared_imports").apply {
            if (!exists()) mkdirs()
        }
        val outItems = mutableListOf<Map<String, String>>()
        val ts = System.currentTimeMillis()
        val maxImageBytes = 50L * 1024L * 1024L // 50 MB 上限

        uris.forEachIndexed { idx, uri ->
            try {
                // 安全防护：仅允许 content:// URI，拒绝恶意应用传入 file:// 窥探应用私有目录文件
                if (uri.scheme != android.content.ContentResolver.SCHEME_CONTENT) {
                    return@forEachIndexed
                }
                val mime = contentResolver.getType(uri)
                if (mime != null && !mime.startsWith("image/")) return@forEachIndexed
                val ext = MimeTypeMap.getSingleton()
                    .getExtensionFromMimeType(mime)
                    ?.takeIf { it.isNotBlank() }
                    ?: "png"
                val (albumName, displayName) = resolveUriMeta(uri, idx)
                val dest = File(dir, "share_${ts}_$idx.$ext")
                val header = ByteArray(16)
                var headerRead = 0
                var totalBytes = 0L
                var exceededLimit = false

                contentResolver.openInputStream(uri)?.use { input ->
                    FileOutputStream(dest).use { output ->
                        val buffer = ByteArray(8192)
                        while (true) {
                            val n = input.read(buffer)
                            if (n <= 0) break
                            if (headerRead < header.size) {
                                val copyLen = minOf(n, header.size - headerRead)
                                System.arraycopy(buffer, 0, header, headerRead, copyLen)
                                headerRead += copyLen
                            }
                            totalBytes += n
                            if (totalBytes > maxImageBytes) {
                                exceededLimit = true
                                break
                            }
                            output.write(buffer, 0, n)
                        }
                    }
                }
                if (exceededLimit || totalBytes <= 0L || !isValidImageMagic(header, headerRead)) {
                    dest.delete()
                    return@forEachIndexed
                }
                var finalDest = dest
                // 若分享的是 HEIC / HEIF / AVIF / BMP 等非标准网页格式，自动在 Android 原生层转为标准 JPEG
                if (!isStandardWebMagic(header, headerRead)) {
                    val jpgDest = File(dir, "share_${ts}_$idx.jpg")
                    if (transcodeUriToJpegFile(uri, jpgDest)) {
                        dest.delete()
                        finalDest = jpgDest
                    }
                }
                if (finalDest.exists() && finalDest.length() > 0L) {
                    outItems.add(
                        mapOf(
                            "path" to finalDest.absolutePath,
                            "albumName" to albumName,
                            "displayName" to displayName
                        )
                    )
                }
            } catch (_: Throwable) {
                // 跳过单张不可读的图片，继续处理其余图片
            }
        }
        return outItems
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
        ioExecutor.shutdown()
        super.onDestroy()
    }
}
