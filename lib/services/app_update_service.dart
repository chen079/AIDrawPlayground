import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

class AppReleaseInfo {
  final String version;
  final String tagName;
  final String releaseNotes;
  final String htmlUrl;
  final String? apkDownloadUrl;
  final String? windowsInstallerUrl;
  final String? windowsZipUrl;

  const AppReleaseInfo({
    required this.version,
    required this.tagName,
    required this.releaseNotes,
    required this.htmlUrl,
    this.apkDownloadUrl,
    this.windowsInstallerUrl,
    this.windowsZipUrl,
  });

  String? get preferredWindowsUrl => windowsInstallerUrl ?? windowsZipUrl;

  String? get preferredDownloadUrl {
    if (!kIsWeb && Platform.isWindows) {
      return preferredWindowsUrl;
    }
    return apkDownloadUrl;
  }

  String get preferredDownloadLabel {
    if (!kIsWeb && Platform.isWindows) {
      if (windowsInstallerUrl != null) return '下载 Windows 安装包';
      if (windowsZipUrl != null) return '下载 Windows 便携版';
      return '查看发布页';
    }
    return apkDownloadUrl != null ? '下载 APK' : '查看发布页';
  }
}

/// 应用内 GitHub Releases 新版本检查服务（支持 Android APK 与 Windows 安装包/便携包识别）
class AppUpdateService {
  /// 当前应用版本：CI 构建自动通过 `--dart-define=APP_VERSION=...` 从 pubspec.yaml 注入，
  /// 默认值与 pubspec.yaml 保持一致（由单元测试强制校验防漂移）
  static const String currentVersion = String.fromEnvironment(
    'APP_VERSION',
    defaultValue: '1.7.6',
  );
  static const String repoOwner = 'chen079';
  static const String repoName = 'AIDrawPlayground';

  /// 语义化版本号比较：remote > current 时返回 true
  static bool isNewerVersion(String remote, String current) {
    List<int> parse(String v) {
      final clean =
          v.trim().replaceFirst(RegExp(r'^[vV]'), '').split('+').first.split('-').first;
      return clean.split('.').map((e) => int.tryParse(e) ?? 0).toList();
    }

    final r = parse(remote);
    final c = parse(current);
    final len = r.length > c.length ? r.length : c.length;
    for (var i = 0; i < len; i++) {
      final rv = i < r.length ? r[i] : 0;
      final cv = i < c.length ? c[i] : 0;
      if (rv != cv) return rv > cv;
    }
    return false;
  }

  /// 解析 GitHub Release JSON，提取版本号、更新说明及各平台下载直链
  static AppReleaseInfo? parseReleaseJson(
    Map<String, dynamic> data, {
    String current = currentVersion,
  }) {
    final tag = (data['tag_name'] as String? ?? '').trim();
    if (tag.isEmpty || !isNewerVersion(tag, current)) {
      return null;
    }

    String? apkUrl;
    String? arm64ApkUrl;
    String? windowsInstallerUrl;
    String? windowsZipUrl;

    final assets = data['assets'];
    if (assets is List) {
      for (final a in assets) {
        if (a is! Map) continue;
        final name = (a['name'] as String? ?? '').toLowerCase();
        final dl = a['browser_download_url'] as String?;
        if (dl == null || dl.isEmpty) continue;

        if (name.endsWith('.apk')) {
          if (name.contains('arm64')) {
            arm64ApkUrl ??= dl;
          }
          apkUrl ??= dl;
        } else if (name.endsWith('.exe') &&
            (name.contains('windows') || name.contains('setup') || name.contains('win'))) {
          windowsInstallerUrl ??= dl;
        } else if (name.endsWith('.zip') && (name.contains('windows') || name.contains('win'))) {
          windowsZipUrl ??= dl;
        }
      }
    }

    return AppReleaseInfo(
      version: tag.replaceFirst(RegExp(r'^[vV]'), ''),
      tagName: tag,
      releaseNotes: (data['body'] as String? ?? '').trim(),
      htmlUrl: (data['html_url'] as String? ??
              'https://github.com/$repoOwner/$repoName/releases/tag/$tag')
          .trim(),
      apkDownloadUrl: arm64ApkUrl ?? apkUrl,
      windowsInstallerUrl: windowsInstallerUrl,
      windowsZipUrl: windowsZipUrl,
    );
  }

  Future<AppReleaseInfo?> checkForUpdate({String current = currentVersion}) async {
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 12),
        receiveTimeout: const Duration(seconds: 15),
        validateStatus: (_) => true,
      ),
    );
    try {
      final resp = await dio.get(
        'https://api.github.com/repos/$repoOwner/$repoName/releases/latest',
        options: Options(
          headers: const {'Accept': 'application/vnd.github+json'},
        ),
      );
      if ((resp.statusCode ?? 0) < 200 ||
          (resp.statusCode ?? 0) >= 300 ||
          resp.data is! Map) {
        return null;
      }
      return parseReleaseJson(
        Map<String, dynamic>.from(resp.data as Map),
        current: current,
      );
    } finally {
      dio.close();
    }
  }
}
