import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import '../domain/image_utils.dart';
import '../models/agent_models.dart';
import '../models/reference_asset.dart';
import '../models/task_models.dart';
import '../storage/image_store.dart';
import '../storage/local_database.dart';
import 'cloud_sync_service.dart';

class ImageRepairSummary {
  final int scannedFiles;
  final int incompatibleFound;
  final int repairedCount;
  final int failedCount;
  final int updatedAssets;
  final int updatedTasks;
  final int updatedConversations;

  const ImageRepairSummary({
    this.scannedFiles = 0,
    this.incompatibleFound = 0,
    this.repairedCount = 0,
    this.failedCount = 0,
    this.updatedAssets = 0,
    this.updatedTasks = 0,
    this.updatedConversations = 0,
  });
}

/// 跨平台图片格式标准化与存量 HEIC/HEIF/AVIF/BMP/TIFF 兼容修复服务（方案 A）：
/// - PNG / JPEG / WebP / GIF / SVG：零开销直通；
/// - BMP / TIFF / TGA / ICO / PSD 等：纯 Dart `package:image` 在 Isolate 中自动转标准 PNG/JPEG；
/// - HEIC / HEIF / AVIF 等原生编码格式：
///   - Android：通过原生 `ImageDecoder` / `BitmapFactory` 秒转标准高质量 JPEG（自动校正 EXIF 旋转）；
///   - Windows：通过系统原生 WinRT WIC (`Windows.Graphics.Imaging`) 秒转标准 sRGB JPEG（自动校正 EXIF 旋转，零额外 DLL 依赖）。
class ImageTranscodeService {
  static const MethodChannel _androidChannel =
      MethodChannel('com.chen079.ai_draw_playground/image_transcode');

  static int _tmpCounter = 0;

  /// 若输入字节非标准通用图片格式（如 HEIC/HEIF/AVIF/BMP/TIFF），自动转为标准 JPEG/PNG；
  /// 已是标准格式时直接原样返回；若当前平台缺少解码器则返回 null。
  static Future<({Uint8List bytes, String mimeType})?> normalizeToStandardImage(
    Uint8List bytes, {
    String? hintMime,
  }) async {
    if (bytes.isEmpty) return null;
    final detected = ImageUtils.detectMimeFromBytes(
      bytes,
      fallback: 'application/octet-stream',
    );
    if (ImageUtils.isStandardWebImageMime(detected)) {
      return (bytes: bytes, mimeType: detected);
    }

    // 1. 先尝试纯 Dart `package:image`（BMP / TIFF / TGA / ICO / PSD / PNM 等全平台秒转）
    try {
      final pureResult = await compute(_transcodeWithDartImage, bytes);
      if (pureResult != null) return pureResult;
    } catch (_) {}

    // 2. Android：系统原生 ImageDecoder / BitmapFactory（天生支持 HEIC / HEIF / AVIF / DNG）
    if (!kIsWeb && Platform.isAndroid) {
      final androidJpeg = await _transcodeViaAndroidNative(bytes);
      if (androidJpeg != null && androidJpeg.isNotEmpty) {
        return (bytes: androidJpeg, mimeType: 'image/jpeg');
      }
    }

    // 3. Windows：系统原生 WinRT WIC (Windows.Graphics.Imaging)
    if (!kIsWeb && Platform.isWindows) {
      final winJpeg = await _transcodeViaWindowsWic(bytes);
      if (winJpeg != null && winJpeg.isNotEmpty) {
        return (bytes: winJpeg, mimeType: 'image/jpeg');
      }
    }

    return null;
  }

  static ({Uint8List bytes, String mimeType})? _transcodeWithDartImage(
    Uint8List bytes,
  ) {
    final decoded = img.decodeImage(bytes);
    if (decoded == null || decoded.width <= 0 || decoded.height <= 0) {
      return null;
    }
    final oriented = img.bakeOrientation(decoded);
    if (oriented.hasAlpha) {
      return (
        bytes: Uint8List.fromList(img.encodePng(oriented)),
        mimeType: 'image/png',
      );
    }
    return (
      bytes: Uint8List.fromList(img.encodeJpg(oriented, quality: 92)),
      mimeType: 'image/jpeg',
    );
  }

  static Future<Uint8List?> _transcodeViaAndroidNative(Uint8List bytes) async {
    try {
      final result = await _androidChannel.invokeMethod<Uint8List>(
        'transcodeToJpeg',
        {'bytes': bytes, 'quality': 94},
      );
      if (result != null && result.isNotEmpty) {
        return result;
      }
    } catch (_) {}
    return null;
  }

  /// 调用 Windows 10/11 原生 WinRT WIC (`Windows.Graphics.Imaging`) 转码 HEIC/HEIF/AVIF -> sRGB JPEG
  /// （路径通过环境变量传递，零命令注入风险，临时文件在 finally 中严格清理）
  static Future<Uint8List?> _transcodeViaWindowsWic(Uint8List bytes) async {
    final stamp = '${pid}_${DateTime.now().microsecondsSinceEpoch}_${++_tmpCounter}';
    final inFile = File(p.join(Directory.systemTemp.path, 'aidraw_wic_in_$stamp.img'));
    final outFile = File(p.join(Directory.systemTemp.path, 'aidraw_wic_out_$stamp.jpg'));
    try {
      await inFile.writeAsBytes(bytes, flush: true);
      const psScript = r'''
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Runtime.WindowsRuntime
$null = [Windows.Storage.StorageFile, Windows.Storage, ContentType=WindowsRuntime]
$null = [Windows.Storage.StorageFolder, Windows.Storage, ContentType=WindowsRuntime]
$null = [Windows.Storage.FileAccessMode, Windows.Storage, ContentType=WindowsRuntime]
$null = [Windows.Storage.CreationCollisionOption, Windows.Storage, ContentType=WindowsRuntime]
$null = [Windows.Graphics.Imaging.BitmapDecoder, Windows.Graphics.Imaging, ContentType=WindowsRuntime]
$null = [Windows.Graphics.Imaging.BitmapEncoder, Windows.Graphics.Imaging, ContentType=WindowsRuntime]
$null = [Windows.Graphics.Imaging.BitmapTransform, Windows.Graphics.Imaging, ContentType=WindowsRuntime]
$null = [Windows.Graphics.Imaging.BitmapPixelFormat, Windows.Graphics.Imaging, ContentType=WindowsRuntime]
$null = [Windows.Graphics.Imaging.BitmapAlphaMode, Windows.Graphics.Imaging, ContentType=WindowsRuntime]
$null = [Windows.Graphics.Imaging.ExifOrientationMode, Windows.Graphics.Imaging, ContentType=WindowsRuntime]
$null = [Windows.Graphics.Imaging.ColorManagementMode, Windows.Graphics.Imaging, ContentType=WindowsRuntime]
$asTaskGeneric = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' })[0]
$asTaskAction = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncAction' })[0]
function Await($op, $type) { $m = $asTaskGeneric.MakeGenericMethod($type); $t = $m.Invoke($null, @($op)); $t.Wait(); $t.Result }
function AwaitAction($op) { $t = $asTaskAction.Invoke($null, @($op)); $t.Wait() }
$inFile = Await ([Windows.Storage.StorageFile]::GetFileFromPathAsync($env:AIDRAW_WIC_IN)) ([Windows.Storage.StorageFile])
$inStream = Await ($inFile.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
try {
  $decoder = Await ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($inStream)) ([Windows.Graphics.Imaging.BitmapDecoder])
  $transform = New-Object Windows.Graphics.Imaging.BitmapTransform
  $sb = Await ($decoder.GetSoftwareBitmapAsync([Windows.Graphics.Imaging.BitmapPixelFormat]::Bgra8, [Windows.Graphics.Imaging.BitmapAlphaMode]::Premultiplied, $transform, [Windows.Graphics.Imaging.ExifOrientationMode]::RespectExifOrientation, [Windows.Graphics.Imaging.ColorManagementMode]::ColorManageToSRgb)) ([Windows.Graphics.Imaging.SoftwareBitmap])
  $outFolder = Await ([Windows.Storage.StorageFolder]::GetFolderFromPathAsync([System.IO.Path]::GetDirectoryName($env:AIDRAW_WIC_OUT))) ([Windows.Storage.StorageFolder])
  $outStorage = Await ($outFolder.CreateFileAsync([System.IO.Path]::GetFileName($env:AIDRAW_WIC_OUT), [Windows.Storage.CreationCollisionOption]::ReplaceExisting)) ([Windows.Storage.StorageFile])
  $outStream = Await ($outStorage.OpenAsync([Windows.Storage.FileAccessMode]::ReadWrite)) ([Windows.Storage.Streams.IRandomAccessStream])
  try {
    $encoder = Await ([Windows.Graphics.Imaging.BitmapEncoder]::CreateAsync([Windows.Graphics.Imaging.BitmapEncoder]::JpegEncoderId, $outStream)) ([Windows.Graphics.Imaging.BitmapEncoder])
    $encoder.SetSoftwareBitmap($sb)
    AwaitAction ($encoder.FlushAsync())
  } finally {
    $outStream.Dispose()
  }
} finally {
  $inStream.Dispose()
}
''';
      final result = await Process.run(
        'powershell',
        ['-NoProfile', '-NonInteractive', '-Command', psScript],
        environment: {
          'AIDRAW_WIC_IN': inFile.path,
          'AIDRAW_WIC_OUT': outFile.path,
        },
      ).timeout(const Duration(seconds: 25));

      if (result.exitCode == 0 && await outFile.exists()) {
        final outBytes = await outFile.readAsBytes();
        if (outBytes.isNotEmpty && ImageUtils.isStandardWebImageBytes(outBytes)) {
          return outBytes;
        }
      }
    } catch (_) {
    } finally {
      try {
        if (await inFile.exists()) await inFile.delete();
      } catch (_) {}
      try {
        if (await outFile.exists()) await outFile.delete();
      } catch (_) {}
    }
    return null;
  }

  /// 扫描并一键修复本机 ImageStore 中所有非标准格式图片（如伪装成 .png 的 HEIC/HEIF/AVIF/BMP/TIFF）：
  /// - 逐张转码为标准 JPEG/PNG 并按新 SHA-256 写入 ImageStore；
  /// - 自动更新全部资产库条目、画廊任务、Agent 对话的引用与 updatedAt，并写入旧资产内容墓碑以便下次云同步无重复替换云端与对端。
  static Future<ImageRepairSummary> repairIncompatibleStoredImages({
    required LocalDatabase db,
    required ImageStore imageStore,
    required CloudSyncService cloudSyncService,
    Future<({Uint8List bytes, String mimeType})?> Function(Uint8List bytes)?
        transcoderOverride,
    void Function(int current, int total, String stage)? onProgress,
  }) async {
    final allIds = (await imageStore.listImageIds()).toList();
    final incompatibleIds = <String>[];

    onProgress?.call(0, allIds.length, '正在扫描本机图片文件头…');
    for (var i = 0; i < allIds.length; i++) {
      final id = allIds[i];
      final filePath = await imageStore.getFilePath(id);
      if (filePath == null) continue;
      try {
        final raf = await File(filePath).open();
        try {
          final header = await raf.read(32);
          if (header.isNotEmpty && !ImageUtils.isStandardWebImageBytes(header)) {
            incompatibleIds.add(id);
          }
        } finally {
          await raf.close();
        }
      } catch (_) {}
    }

    if (incompatibleIds.isEmpty) {
      return ImageRepairSummary(scannedFiles: allIds.length);
    }

    final remapped = <String, ({String newId, String mimeType, ImageDimensions? dims})>{};
    var failedCount = 0;
    final transcoder = transcoderOverride ?? normalizeToStandardImage;

    for (var i = 0; i < incompatibleIds.length; i++) {
      final oldId = incompatibleIds[i];
      onProgress?.call(
        i + 1,
        incompatibleIds.length,
        '正在转码不兼容图片 (${i + 1}/${incompatibleIds.length})…',
      );
      try {
        final rawBytes = await imageStore.readBytes(oldId);
        if (rawBytes == null || rawBytes.isEmpty) {
          failedCount++;
          continue;
        }
        final converted = await transcoder(rawBytes);
        if (converted == null || converted.bytes.isEmpty) {
          failedCount++;
          continue;
        }
        final newId = await imageStore.saveBytes(
          converted.bytes,
          mimeType: converted.mimeType,
        );
        final d = ImageUtils.decodeDimensions(
          converted.bytes,
          mimeType: converted.mimeType,
        );
        remapped[oldId] = (
          newId: newId,
          mimeType: converted.mimeType,
          dims: d != null ? ImageDimensions(d.width, d.height) : null,
        );
      } catch (_) {
        failedCount++;
      }
    }

    if (remapped.isEmpty) {
      return ImageRepairSummary(
        scannedFiles: allIds.length,
        incompatibleFound: incompatibleIds.length,
        repairedCount: 0,
        failedCount: failedCount,
      );
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    var updatedAssets = 0;
    var updatedTasks = 0;
    var updatedConvs = 0;
    final tombstonesToRecord = <(String, String)>[];

    // 1. 更新角色/风格资产库引用 + 写入旧 HEIC 内容墓碑，确保云同步时干净替换旧条目且不重复
    final rawAssets = await db.getKv('reference_assets_v1');
    if (rawAssets != null && rawAssets.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawAssets);
        if (decoded is List) {
          final items = decoded
              .whereType<Map>()
              .map((e) => ReferenceAssetItem.fromJson(Map<String, dynamic>.from(e)))
              .toList();
          final nextItems = <ReferenceAssetItem>[];
          var dirty = false;
          for (final item in items) {
            final hit = remapped[item.imageId];
            if (hit != null && hit.newId != item.imageId) {
              dirty = true;
              updatedAssets++;
              tombstonesToRecord.add(
                ('assetContent', '${item.libraryId}::${item.imageId}'),
              );
              nextItems.add(
                ReferenceAssetItem(
                  id: item.id,
                  libraryId: item.libraryId,
                  name: item.name,
                  hasCustomName: item.hasCustomName,
                  imageId: hit.newId,
                  mimeType: hit.mimeType,
                  role: item.role,
                  note: item.note,
                  selectedAsReference: item.selectedAsReference,
                  isGeneratedOutput: item.isGeneratedOutput,
                  contentHash: hit.newId,
                  sourceFileStamp: item.sourceFileStamp,
                  createdAt: item.createdAt,
                  updatedAt: now,
                  lastUsedAt: item.lastUsedAt,
                ),
              );
            } else {
              nextItems.add(item);
            }
          }
          if (dirty) {
            await db.putKv(
              'reference_assets_v1',
              jsonEncode(nextItems.map((e) => e.toJson()).toList()),
            );
          }
        }
      } catch (_) {}
    }

    // 2. 更新画廊任务引用
    List<String> mapList(List<String> ids, void Function() onHit) {
      var changed = false;
      final out = ids.map((id) {
        final hit = remapped[id];
        if (hit != null && hit.newId != id) {
          changed = true;
          return hit.newId;
        }
        return id;
      }).toList();
      if (changed) onHit();
      return out;
    }

    String? mapSingle(String? id, void Function() onHit) {
      if (id == null) return null;
      final hit = remapped[id];
      if (hit != null && hit.newId != id) {
        onHit();
        return hit.newId;
      }
      return id;
    }

    final tasks = await db.loadTasks();
    for (final t in tasks) {
      var changed = false;
      void mark() => changed = true;
      final nextOutputs = mapList(t.outputImageIds, mark);
      final nextInputs = mapList(t.inputImageIds, mark);
      final nextTrans = mapList(t.transparentOriginalImages, mark);
      final nextPartials = mapList(t.streamPartialImageIds, mark);
      final nextMask = mapSingle(t.maskImageId, mark);
      final nextMarkup = mapSingle(t.markupImageId, mark);
      final nextPreview = mapSingle(t.partialPreviewImageId, mark);
      if (changed) {
        final nextDims = Map<String, ImageDimensions>.from(t.imageDimensions);
        for (final entry in remapped.entries) {
          final existingDim = nextDims.remove(entry.key);
          if (entry.value.dims != null) {
            nextDims[entry.value.newId] = entry.value.dims!;
          } else if (existingDim != null) {
            nextDims[entry.value.newId] = existingDim;
          }
        }
        await db.putTask(
          t.copyWith(
            outputImageIds: nextOutputs,
            inputImageIds: nextInputs,
            transparentOriginalImages: nextTrans,
            streamPartialImageIds: nextPartials,
            maskImageId: nextMask,
            markupImageId: nextMarkup,
            partialPreviewImageId: nextPreview,
            imageDimensions: nextDims,
            updatedAt: now,
          ),
        );
        updatedTasks++;
      }
    }

    // 3. 更新 Agent 对话及分支中的图片引用
    final convs = await db.loadAgentConversations();
    for (final c in convs) {
      var changed = false;
      void mark() => changed = true;
      AgentMessage mapMsg(AgentMessage m) {
        final nextIds = mapList(m.imageIds, mark);
        return m.copyWith(imageIds: nextIds);
      }

      final nextMsgs = c.messages.map(mapMsg).toList();
      final nextBranches =
          c.branches.map((b) => b.map(mapMsg).toList()).toList();
      if (changed) {
        await db.putAgentConversation(
          c.copyWith(
            messages: nextMsgs,
            branches: nextBranches,
            updatedAt: now,
          ),
        );
        updatedConvs++;
      }
    }

    if (tombstonesToRecord.isNotEmpty) {
      await cloudSyncService.recordTombstonesBatch(tombstonesToRecord);
    }

    // 4. 删除已被替换的旧 HEIC 孤立文件
    final stillNewIds = remapped.values.map((v) => v.newId).toSet();
    await imageStore.deleteIfUnreferenced(remapped.keys, stillNewIds);

    return ImageRepairSummary(
      scannedFiles: allIds.length,
      incompatibleFound: incompatibleIds.length,
      repairedCount: remapped.length,
      failedCount: failedCount,
      updatedAssets: updatedAssets,
      updatedTasks: updatedTasks,
      updatedConversations: updatedConvs,
    );
  }
}
